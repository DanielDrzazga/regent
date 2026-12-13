# Regent — map of SDD skills and agents

> SDD rules: `context/sdd.md`.

## Commands

Skills other than `/regent:status` are run only by the user (`disable-model-invocation`). When
the flow leads to another skill, give the ready command to type instead of reproducing its steps.

**Core cycle** — start here: `/regent:status`

| Command | Role |
|---------|------|
| `/regent:status` | Project state |
| `/regent:init` | Initialization of `ai/docs/` (stack, patterns, conventions) + Makefile |
| `/regent:propose` | Spec before code (proposal, specs, design, tasks) |
| `/regent:apply` | TDD implementation (Red → Green → Refactor) |
| `/regent:verify` | 9-stage verification |
| `/regent:archive` | Merge delta specs → main, retrospective, archive (`--abandon`) |

**Extras**

| Command | Role |
|---------|------|
| `/regent:bugfix` | Bug fix in dev/staging (with a regression test) |
| `/regent:hotfix` | Critical fix in production (max 3 files / 2 modules) |
| `/regent:refactor` | Refactoring without behavior change (INVARIANTS) |
| `/regent:revise` | Update of `ai/docs/` when the approach changes |
| `/regent:logging` | Log instrumentation per `logging-patterns.md` |
| `/regent:testing` | Writing and verifying tests |
| `/regent:code-review` | Peer review of changes |
| `/regent:commit` | Atomic commits per git-workflow |
| `/regent:debugging` | Systematic diagnosis (fix via `/regent:bugfix`) |
| `/regent:dependency-update` | Dependency updates and security patches |
| `/regent:dashboard` | HTML kanban board of the SDD cycle (kept fresh by hooks) |
| `/regent:explore` | Read-only analysis without commits |
| `/regent:wiki` | Business wiki in Obsidian (`ai/wiki/`) — outside the SDD cycle |

Autopilot (unattended runs from a task board, up to an MR) is a script, not a skill: `docs/autopilot.md`.

## Agents (delegated by commands)

`regent:architect`, `regent:spec-writer`, `regent:backend-dev`, `regent:frontend-dev`,
`regent:code-reviewer`, `regent:qa-engineer`, `regent:dba`, `regent:security-auditor`, `regent:logging-engineer`
— the model per agent is defined in the plugin's `agents/*.md`
(Opus for design/security/review, Sonnet for implementation).

**Delegation rule (key!):** the agent's model works ONLY when the command actually
runs it as a subagent (Agent tool). When a command names an agent —
**delegate to the subagent by the full name `regent:<agent>`**, do not do its work "in place"
in the main session (then it runs on the session's model, not on the agent's model).

**Subagent contract** (question loop, artifacts for approval): `context/subagent.md`.

Which agent each command runs: the command's own "Agent" section.
