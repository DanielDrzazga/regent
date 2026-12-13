---
description: Dependency updates and security patches (baseline, audit, approval, update per package, report)
disable-model-invocation: true
argument-hint: '[security-only|all|specific <pkg>]'
allowed-tools: Agent, Read, Write, Edit, Grep, Glob, AskUserQuestion, Bash(make:*), Bash(date:*), Bash(git status:*), Bash(git branch:*), Bash(git switch:*), Bash(git symbolic-ref:*), Bash(git restore:*), Bash(git add:*), Bash(git commit:*)
---

# /regent:dependency-update — Dependency and patch updates

**Goal:** update dependencies through the project's `make deps-*` targets, one approved package (or coherent
group) at a time, each kept only with a green `make check`. Every `make` target below resolves through the `make`
contract (`context/subagent.md`): no target (LOCAL mode, no Regent Makefile) → the native command from
`ai/docs/stack/technology.md` or the manifest, and say what you used; none resolvable → STOP and ask, do not guess.
Native package-manager commands are not pre-approved — they prompt.

**Agents:** the main session runs `make`, git and the categorisation. Delegate (Agent) the assessment of a 🔴
vulnerability — does the exploit reach the way the project uses the package — to `regent:security-auditor`
(opus), and code adaptation to a breaking change to `regent:backend-dev` / `regent:frontend-dev` by package (sonnet).

## Steps

1. **Baseline.** `git status --porcelain` must be empty — otherwise STOP and ask the user to commit or stash. Then
   `make check`; red → STOP and ask the user: an update on a red baseline cannot be judged.
2. **Branch.** Base = the default branch (`git symbolic-ref refs/remotes/origin/HEAD`, else `main`/`master`),
   unless the user names another. `git switch -c chore/deps-<mode>-$(date +%F) <base>`; the name exists → add
   `-2`, `-3`. Follow the project's branch convention from `ai/docs/conventions/git-workflow.md` when it has one.
3. **Scan.** `make deps-outdated` and `make deps-audit`. Categorise: 🔴 vulnerability, 🟡 major, 🟢 minor/patch.
   Target versions: `deps-update` reaches "Wanted" (the manifest range), `deps-upgrade` reaches "Latest".
   Any 🔴 → one `regent:security-auditor` run for all of them; its verdict goes into the reason column of step 5.
4. **Select by mode** (no argument → `security-only`):
   - `security-only` — only 🔴, via `deps-update`. A fix only "Latest" has (outside the range) → 🟡 for that package.
   - `all` — 🔴 and 🟢; each 🟡 is listed separately and goes in only when the user approves it by name.
   - `specific <pkg>` — only `<pkg>`: 🟢 target by default, the major only when the user approves it.
5. **Approval gate — before any install command.** Show one table: package, current → target version, category,
   reason (CVE / outdated / requested), and the code adaptation a 🟡 needs (from its changelog). Ask the user to
   approve the whole list, a subset, or nothing (AskUserQuestion). Nothing approved → report and stop.
6. **Update each approved package** (or coherent group — e.g. `@types/x` with `x`, or `make deps-audit-fix` approved
   as one group), in order 🔴, 🟢, 🟡:
   - `make deps-update PKG=<pkg>` (🟢, 🔴) or `make deps-upgrade PKG=<pkg>` (approved 🟡), then `make check`.
   - 🟡 red → delegate the adaptation once to the dev agent with the changelog's breaking changes, then `make check`.
   - **Green** → `git status --porcelain`; commit exactly the changed manifest/lock files (and the adapted code
     in a second commit) with explicit paths, also as the commit pathspec (`git commit -m "…" -- <paths>`),
     never `git add .`. Format: `context/sdd.md` → Commit,
     e.g. `chore: (KEY) update <pkg> to <version>`.
   - **Red** → `git restore -- <the changed paths>`, `make install` to resync, `make check` green again; record the
     package with the failing check. Never commit a red update.
7. **Report.**

## Report

```markdown
## Dependency update: <mode> on <branch>
Baseline: make check ✅
| Package | From → To | Category | Result | Commit / reason |
|---------|-----------|----------|--------|-----------------|
| express | 4.18.2 → 4.21.2 | 🔴 CVE-… | updated | abc1234 |
| react   | 18.3.1 → 19.0.0 | 🟡 major | needs a decision | make check: 3 failing tests in web/… |
| lodash  | 4.17.20 → 4.17.21 | 🟢 | skipped — not approved | — |
Remaining audit findings: <none / list>
Next: open the MR from <branch>.
```
