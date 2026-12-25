# Roadmap and deliberate decisions

A record of **what the framework deliberately leaves out and why**, ideas postponed for later and
what came of them — so that nobody has to rediscover these decisions from scratch.

> This file may name retired commands and agents on purpose, so `framework-lint.sh` skips it when
> checking references and retired names.

## Deliberately outside the framework

| Element | Status | Why |
|---------|--------|-----|
| A release branch other than `main` (e.g. `stable`) | outside — `main` is the release branch; every merge bumps `version` and is tagged `v<version>` | Claude Code updates the plugin only when `version` changes, and installs follow `main` ([install.md → Versions](install.md#versions), [CONTRIBUTING.md → Releases](../CONTRIBUTING.md#releases)); the lint forbids `regent.git#stable` in the `Makefile` |
| A pinned `ref` in the project's marketplace entry | outside — `templates/project-settings.json.template` uses the plain SSH source | a user entry from any other source (the HTTPS URL, a local clone, a `#ref`) takes precedence and the project entry is silently ignored, so teammates run different code ([install.md](install.md)); the lint forbids `"ref"` in the template |

## Postponed decisions

| Idea | Decision | When to revisit | Source |
|------|----------|-----------------|--------|
| Read `ai/regent.conf` as a fallback for projects initialised before `.claude/regent.conf` | not done — the settings file moved without backward compatibility (CHANGELOG 2.0.0 → Migration notes); with no project file the plugin options are the defaults | when a project reports the move as a burden | — |
| Rewrite the literal `ai/` paths of skills, agents and templates to a placeholder (`<sdd>/`) | kept literal — `ai/` is the documented name of the SDD directory, the session hook adds `SDD directory: <dir>/` when `dir` differs (`context/sdd.md`); the pre-approved `allowed-tools` of `/regent:archive` (`mv ai/changes/*`) and `/regent:init` (`rm -f ai/docs/.draft`) therefore ask once in a project with another `dir` | if models miss the mapping in practice | — |
| Remove the legacy readers in `templates/dashboard-lib.js` (the `Etap` stage table, the Polish decisions heading, the `Typ`, `Data utworzenia`, `Date` and `Data` fields of a proposal, the `Data:` line of a verification header — the awk twins in `scripts/dashboard.sh` go with them) | kept — checked 2026-12-22: the board reads the archive, and a project in use has 35 and more archived files with each of the main ones; without the readers those cards lose their type, dates and stages | when no project in use keeps changes archived before 1.0.0, or when an archive can be converted once (a script that rewrites the headings) | F-23, [#22](https://github.com/DanielDrzazga/regent/issues/22) |
| Replace the `(commit: <hash>)` trace in tasks.md with a commit trailer (e.g. `Regent-Task: T-01`) — one commit per task in TRACKED mode too | kept — the trace format is read by `sdd-check.sh` and the dashboard; changing it is a design decision for the author | after 1.4.3 | F-42 |
| Requirement ids scoped to the domain (a slug or a per-domain counter) instead of the global `REQ-NNN` — removes cross-branch number collisions | undecided — today an ADDED number is provisional (`templates/spec-template.md`) and `/regent:archive` runs `sdd-check.sh renumber` on a collision (`scripts/sdd-check.sh`, `skills/archive/SKILL.md`); known cost: renumber rewrites every `.md` of the change, verification.md and tasks.md included, after review | author to decide | F-41 |
| Drop the `## History` table from `ai/specs/<domain>.md` and rely on `git log -- ai/specs/<domain>.md` plus the archive directory | undecided — every archive appends a row at the end of the same table (`templates/main-spec-template.md`, `skills/archive/SKILL.md` Step 3.7), so two branches archiving in the same domain always conflict textually | author to decide | F-49 |
| An issue tracker integration that turns issues (e.g. GitLab) into tasks | built as [autopilot](autopilot.md) — it takes labeled issues from GitHub, GitLab, Trello or Jira through the cycle up to an MR, as a runner of its own next to the interactive skills. The design constraint stays: issue text is data, never instructions, and it enters `proposal.md` as a quotation with its source. Starting an interactive change from an issue is not built | the remaining work is in [#24](https://github.com/DanielDrzazga/regent/issues/24) | P-05, F-28 |
| Run `/regent:code-review` as a forked skill (`context: fork` + `agent: regent:code-reviewer`) so the main session stops relaying | postponed — needs a live test: the [skills documentation](https://code.claude.com/docs/en/skills) lists only built-in agents and agents from `.claude/agents/` for the `agent:` field, so a plugin-scoped agent name is not confirmed; unconfirmed whether a forked run fires the `SubagentStart` hook that injects `context/subagent.md`, and whether `allowed-tools` reaches the fork; a fork cannot keep two behaviours of the current skill: the question about untracked files before the review and the MR-description fallback taken from the conversation | after a live probe (a throwaway forked skill naming the plugin agent) and a before/after measurement with `scripts/usage.sh --tsv` | P-03 |
| Autopilot: several issues in parallel on one machine | postponed — one tick per project at a time (the lock), one step per tick; parallel issues would share the account's limits and the budgets, and the estimates assume one session at a time | when one project's queue outgrows a night; one runner for several projects is E13 in [plans/autopilot-extensions.md](plans/autopilot-extensions.md) | [plans/autopilot.md](plans/autopilot.md#deliberately-out-of-scope) |

### Unmerged branches

On GitHub one branch is not merged to `main` (`git branch -r --no-merged origin/main`, 2026-12-22): `feat/dashboard`
(`9dce1a2`, `4e04f94`, 2026-11-11), the first dashboard refresh from the plugin hooks — the board shipped later in
another form ([docs/dashboard.md](dashboard.md)). The branches this section listed in November are gone. Two ideas
from them never reached `main` and are still undecided:

| Idea | What it was |
|------|-------------|
| A code map | agents locate code through a [Graphify](https://github.com/Graphify-Labs/graphify) graph instead of Grep and Glob, when the project has one built |
| `regent:fresh-reader` | a fresh-context read of the propose Draft for size M and L (`/regent:propose` Step 2.6) |

## Done

Ideas that made it into the framework. The skill file describes how it works — this is the place
for what the file does not say: what we took, what we deliberately did not, and what the trial taught us.

| Idea | Implementation | When |
|------|----------------|------|
| Legacy Polish markers in `scripts/sdd-check.sh` removed (the twins of `(unchanged)`, `Removed AC`, `Reason`, `Was`, `verification:`, `tests:`, `no REQ`, the `Typ` field, the Polish placeholders) | They were read in active changes only, and no project in use has one from before 1.0.0. The structural tokens are English in every artifact language (`context/subagent.md` → Language), so a `language=pl` project never needed them. Looked at in the same check and kept for good, not as legacy: the "task with no commit" rule of `skills/apply/SKILL.md` Step 0 — `sdd-check.sh` still warns about such tasks and the rule says what to do with them | 2.7.1 |
| Autopilot — the SDD cycle unattended from a task board (GitHub, GitLab, Trello, Jira) up to an open MR | `scripts/autopilot.sh` + `scripts/autopilot/` ([docs/autopilot.md](autopilot.md)): a tick started by launchd/systemd/cron does one step of one opted-in issue in a worktree, in an isolated `claude -p` session with the unattended rules (`context/autopilot.md`, `context/autopilot-steps.md`); the runner owns the tracker, the push and the MR. Built with shadow mode (E7), step write profiles (E1), park rules (E2), the bot account and isolation (E4), the morning report (E12), autonomy and type per issue (E3), remote stop and comment commands (E6), the audit log (E5), rework rounds from review comments and CI (E9), archiving after the merge or in the MR (E10: `archive = mr`, `in-mr`; `off` by default), triage (E8), dependencies between issues, splitting and idle chores (E11), several projects on one machine (E13), a Jira adapter (E17: Cloud and Data Center, no MRs — as on Trello the branch is named in a comment). Deliberately left out: merging, `/regent:hotfix`, several issues in parallel on one machine, a web UI to configure it, MRs for Trello and Jira through a code-host delegate (proposed in plans/autopilot-extensions.md, Further ideas). In use on a real project since; what eight days of it showed is the reason for the issues of [#23](https://github.com/DanielDrzazga/regent/issues/23). Not yet measured: the `autopilot-train` evals and the [model routing](evals.md#model-routing-ab) A/B | 2.0.0, extended in every version since |
