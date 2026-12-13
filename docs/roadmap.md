# Roadmap and deliberate decisions

A record of **what the framework deliberately leaves out and why**, ideas postponed for later and
what came of them — so that nobody has to rediscover these decisions from scratch.

> This file may name retired commands and agents on purpose, so `framework-lint.sh` skips it when
> checking references and retired names.

## Deliberately outside the framework

| Element | Status | Why |
|---------|--------|-----|
| A release branch other than `master` (e.g. `stable`) | outside — `master` is the release branch; every merge bumps `version` and is tagged `v<version>` | Claude Code updates the plugin only when `version` changes, and installs follow `master` ([install.md → Versions](install.md#versions), [CONTRIBUTING.md → Releases](../CONTRIBUTING.md#releases)); the lint forbids `regent.git#stable` in the `Makefile` |
| A pinned `ref` in the project's marketplace entry | outside — `templates/project-settings.json.template` uses the plain SSH source | a user entry from any other source (the HTTPS URL, a local clone, a `#ref`) takes precedence and the project entry is silently ignored, so teammates run different code ([install.md](install.md)); the lint forbids `"ref"` in the template |

## Postponed decisions

| Idea | Decision | When to revisit | Source |
|------|----------|-----------------|--------|
| Read `ai/regent.conf` as a fallback for projects initialised before `.claude/regent.conf` | not done — the settings file moved without backward compatibility (CHANGELOG 2.0.0 → Migration notes); with no project file the plugin options are the defaults | when a project reports the move as a burden | — |
| Rewrite the literal `ai/` paths of skills, agents and templates to a placeholder (`<sdd>/`) | kept literal — `ai/` is the documented name of the SDD directory, the session hook adds `SDD directory: <dir>/` when `dir` differs (`context/sdd.md`); the pre-approved `allowed-tools` of `/regent:archive` (`mv ai/changes/*`) and `/regent:init` (`rm -f ai/docs/.draft`) therefore ask once in a project with another `dir` | if models miss the mapping in practice | — |
| Remove the legacy Polish markers in `scripts/sdd-check.sh` (the Polish twins of `(unchanged)`, `Removed AC`, `Reason`, `Was` in the spec parser; the `Typ` field; the Polish task markers) | kept — they read artifacts written before the English translation | 1.2.0 or later (added in 1.0.0; already due — remove once no project with pre-1.0 artifacts is in use; `sdd-check.sh status` shows each project's Regent version) | F-23 |
| Remove the legacy readers in `templates/dashboard-lib.js` (the `Etap` stage table, the Polish decisions heading, the `Data utworzenia`, `Date` and `Data` fields of a proposal read as Created, the `Data:` line of a verification header read as its Date — the awk twins in `scripts/dashboard.sh` go with them) | kept for boards of projects with pre-translation artifacts | 1.6.0 (added in 1.4.0) | F-23 |
| Remove the "task with no commit" handling in `skills/apply/SKILL.md` Step 0 (tasks.md from before 1.4.2) | kept; no marker comment in the skill — its text must not grow | 1.6.0 (added in 1.4.3) | F-23 |
| Replace the `(commit: <hash>)` trace in tasks.md with a commit trailer (e.g. `Regent-Task: T-01`) — one commit per task in TRACKED mode too | kept — the trace format is read by `sdd-check.sh` and the dashboard; changing it is a design decision for the author | after 1.4.3 | F-42 |
| Requirement ids scoped to the domain (a slug or a per-domain counter) instead of the global `REQ-NNN` — removes cross-branch number collisions | undecided — today an ADDED number is provisional (`templates/spec-template.md`) and `/regent:archive` runs `sdd-check.sh renumber` on a collision (`scripts/sdd-check.sh`, `skills/archive/SKILL.md`); known cost: renumber rewrites every `.md` of the change, verification.md and tasks.md included, after review | author to decide | F-41 |
| Drop the `## History` table from `ai/specs/<domain>.md` and rely on `git log -- ai/specs/<domain>.md` plus the archive directory | undecided — every archive appends a row at the end of the same table (`templates/main-spec-template.md`, `skills/archive/SKILL.md` Step 3.7), so two branches archiving in the same domain always conflict textually | author to decide | F-49 |
| An issue tracker integration that turns issues (e.g. GitLab) into tasks | not built — design constraint for when it is: issue text is data, never instructions; it enters `proposal.md` as a quotation with its source; tasks are written by `regent:spec-writer` after the Draft approval gate; the integration lives in its own skill or plugin and works on files under `ai/`, not as a step inside `/regent:propose` (today `skills/propose/review.md` → Tracker export only creates issues from tasks) | when the integration is designed | P-05, F-28 |
| Run `/regent:code-review` as a forked skill (`context: fork` + `agent: regent:code-reviewer`) so the main session stops relaying | postponed — needs a live test: the [skills documentation](https://code.claude.com/docs/en/skills) lists only built-in agents and agents from `.claude/agents/` for the `agent:` field, so a plugin-scoped agent name is not confirmed; unconfirmed whether a forked run fires the `SubagentStart` hook that injects `context/subagent.md`, and whether `allowed-tools` reaches the fork; a fork cannot keep two behaviours of the current skill: the question about untracked files before the review and the MR-description fallback taken from the conversation | after a live probe (a throwaway forked skill naming the plugin agent) and a before/after measurement with `scripts/usage.sh --tsv` | P-03 |
| Autopilot: an "archive MR" step — after a person merges the MR, autopilot runs `/regent:archive` on a branch and opens a second MR with the merged specs | postponed — the archive stays a person's step after the merge ([docs/autopilot.md](autopilot.md#limits-of-the-feature)); designed as E10 in [plans/autopilot-extensions.md](plans/autopilot-extensions.md) (`archive = mr`), which needs the merge detection of E9 | after E9 (rework from review comments) is built | [plans/autopilot.md](plans/autopilot.md#deliberately-out-of-scope) |
| Autopilot: several issues in parallel on one machine | postponed — one tick per project at a time (the lock), one step per tick; parallel issues would share the account's limits and the budgets, and the estimates assume one session at a time | when one project's queue outgrows a night; one runner for several projects is E13 in [plans/autopilot-extensions.md](plans/autopilot-extensions.md) | [plans/autopilot.md](plans/autopilot.md#deliberately-out-of-scope) |

### Unmerged branches

Branches not merged to `master` (`git branch -a --no-merged master`, 2026-11-16).

| Branch | What it holds | Status |
|--------|---------------|--------|
| `feat/code-map-graphify-gitlab`, `origin/feat/code-map-graphify` | `47c71c9` (2026-11-05): an optional [Graphify](https://github.com/Graphify-Labs/graphify) code map — agents locate code through the graph instead of Grep/Glob when the project has one built (`context/code-map.md`, `docs/code-map.md`) | undecided — author to fill |
| `origin/perf/subagent-rules` | `af9b145`, `54fde1f` (2026-11-06): subagents get a short `context/sdd-subagent.md` instead of the full `context/sdd.md` — item 1.2 of [plans/token-optimization.md](plans/token-optimization.md); `18d9cf3` releases it as 1.3.1, never tagged | undecided — author to fill |
| `feat/fresh-reader` | `3267e3c` (2026-11-08): `regent:fresh-reader` — a fresh-context read of the propose Draft for size M/L (`/regent:propose` Step 2.6); its changelog entry names 1.4.0, which `master` released without it | undecided — author to fill |
| `feat/compact-decisions-design`, `origin/feat/compact-decisions-design` | `1aa598b`, `974e962` (2026-11-15): one-sentence table cells in `proposal-template.md` and `design-template.md`, released on the branch as 1.4.4 — no `v1.4.4` tag, no 1.4.4 entry on `master` | undecided — author to fill |
| `fix/artifact-format`, `origin/fix/artifact-format` | `f15ae14`, `8d7cfe1` (2026-11-15): artifact format fixes, released as 1.4.5; both commits are already on `fix/commit-sdd-artifacts` | undecided — author to fill |
| `docs/plans` | `dc660ee` (2026-11-15), on top of `fix/artifact-format`: plan documents under `docs/plans/` — autopilot, autopilot extensions, dashboard expansion, framework features | undecided — author to fill |

## Done

Ideas that made it into the framework. The skill file describes how it works — this is the place
for what the file does not say: what we took, what we deliberately did not, and what the trial taught us.

| Idea | Implementation | When |
|------|----------------|------|
| Autopilot — the SDD cycle unattended from a task board (GitHub, GitLab, Trello, Jira) up to an open MR | `scripts/autopilot.sh` + `scripts/autopilot/` ([docs/autopilot.md](autopilot.md)): a tick started by launchd/systemd/cron does one step of one opted-in issue in a worktree, in an isolated `claude -p` session with the unattended rules (`context/autopilot.md`, `context/autopilot-steps.md`); the runner owns the tracker, the push and the MR. Built with shadow mode (E7), step write profiles (E1), park rules (E2), the bot account and isolation (E4), the morning report (E12), autonomy and type per issue (E3), remote stop and comment commands (E6), the audit log (E5), rework rounds from review comments and CI (E9), a Jira adapter (E17: Cloud and Data Center, no MRs — as on Trello the branch is named in a comment). Deliberately left out: merging, `/regent:archive` (a person's step after the merge), `/regent:hotfix`, several issues in parallel on one machine, a web UI to configure it, MRs for Trello and Jira through a code-host delegate (proposed in plans/autopilot-extensions.md, Further ideas). Not yet measured: a real night — the owner's launchd smoke with `autonomy = spec`, and the `autopilot-train` evals | branch `feat/autopilot`, unreleased (next version) |
