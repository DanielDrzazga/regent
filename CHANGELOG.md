# Changelog

Regent releases. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versions:
[SemVer](https://semver.org/) — MAJOR: a change that needs action in projects (renamed skill, `ai/` layout,
Makefile contract), MINOR: new skill/agent/step, PATCH: fixes and prompt tuning.
Release procedure: [CONTRIBUTING.md → Releases](CONTRIBUTING.md#releases).

## [2.12.0] - 2026-12-25

### Added

- **`regent-skip`** — a label that keeps one issue out of the autopilot queue on every tracker, whatever its other labels
  say. A new issue does not start; one in progress takes no next step and keeps its worktree, branch and labels. Removing
  the label puts it back at the next tick. A tick, `status --tracker` and `/regent status` name the held issue
  ([docs/autopilot.md](docs/autopilot.md#taking-one-issue-out), [#41](https://github.com/DanielDrzazga/regent/issues/41)).
- A one-page [quick start](docs/autopilot.md#quick-start-gitlab) for autopilot on GitLab, with the differences for GitHub, and
  an Autopilot section in the README ([#43](https://github.com/DanielDrzazga/regent/issues/43)).

### Fixed

- `smoke-check.test.sh` takes a free port instead of a computed one, which another program could already hold.

## [2.11.3] - 2026-12-25

### Fixed

- `eval-ab.sh` no longer needs `shasum`. Without it the key of the cached baseline had no eval version, so a baseline from
  before a change of the cases could be reused. The version now comes from `git hash-object`; baselines cached so far run
  once more.

## [2.11.2] - 2026-12-25

### Fixed

- The five-hour limit's own words, "You've hit your 5-hour limit", are recognized as a usage limit. `eval-ab.sh` reported a
  failed eval, or recorded a `discard` from a candidate run the limit had cut; it now stops with exit 4. An autopilot
  step with this text and no `rate_limit_event` counted as a failed attempt; it now waits for the reset.

## [2.11.1] - 2026-12-25

### Changed

- The results of the A/B of `model.apply` and `model.archive` (Opus against Sonnet, 3 runs per side) are in
  [docs/evals.md](docs/evals.md#routes-per-step-apply-and-archive): `model.archive = sonnet` is recommended (-45% cost, the
  same quality), `model.apply = sonnet` (-41% and -45%) is ready for a trial in one project. The defaults stay empty
  ([#17](https://github.com/DanielDrzazga/regent/issues/17)).

## [2.11.0] - 2026-12-23

### Added

- **`model.archive` / `effort.archive`** in `ai/autopilot.conf` — a route for the archive session, empty by default like
  the other route keys; the size keys still do not apply to it. The A/B of `model.apply` and `model.archive`, with its
  commands and its decision rule, is in [docs/evals.md](docs/evals.md#routes-per-step-apply-and-archive); it has not run
  yet ([#17](https://github.com/DanielDrzazga/regent/issues/17)).

## [2.10.0] - 2026-12-23

### Added

- **`sdd-check.sh recheck <change>`** — what a repeated verify has to look at: the files changed since the last round,
  `scope: narrow` or `scope: full` with the reasons, and whether the security review runs again.

### Changed

- A re-run of `/regent:verify` is narrow when `recheck` allows it: the main session reads only `verification.md` and
  `tasks.md`, the reviewers get the diff since the last round with its findings and fix tasks, and with no file changed none
  runs. It is a full run again when the delta spec or `design.md` changed, a file outside Affected Files or another branch
  came in, or the diff is large. Unattended, the security review repeats only when code changed or its last status was not
  green ([#16](https://github.com/DanielDrzazga/regent/issues/16)).

## [2.9.0] - 2026-12-23

### Changed

- An unattended `/regent:verify` settles a low-impact open question itself (wording no AC fixes, when to handle a LOW
  finding, a limitation no user notices): it takes the recommendation, logs an `ASSUMPTION (autopilot)` in
  `verification.md` and the MR description shows it. Lost or duplicated data, money, security above LOW, an AC, what a user
  sees, anything irreversible or out of scope, and any doubt still stop for a person. Interactive verify is unchanged. The
  rules of `/regent:verify` moved to `context/autopilot-verify.md`
  ([#15](https://github.com/DanielDrzazga/regent/issues/15)).

## [2.8.0] - 2026-12-23

### Added

- **`make smoke`** — an optional `Makefile` target for Stage 8 of `/regent:verify`: it starts what it needs, walks the main path
  and stops what it started; it fails → 🔴. `make smoke-ready` says whether it can run on this host. `/regent:init` offers both
  when the repo shows how to start the application, the Node template has an example, `autopilot.sh doctor` checks them
  ([#19](https://github.com/DanielDrzazga/regent/issues/19), [Smoke check](docs/autopilot.md#smoke-check)).

### Changed

- A smoke check that is needed but cannot run is no longer N/A: Stage 8 says `⚠️ not run — <reason>` with the steps to do by
  hand (`### Smoke by hand`), and an autopilot MR shows both. It does not block.
- The runner ends the processes a session left running in its process group.

## [2.7.1] - 2026-12-23

### Removed

- `scripts/sdd-check.sh` no longer reads the Polish markers of artifacts from before 1.0.0: the twins of `(unchanged)`,
  `**Removed AC:**`, `**Reason:**`, `**Was:**`, `verification:`, `tests:` and `no REQ`, the `Typ` field and the Polish
  placeholders. It read them in active changes only; an unfinished change that old needs the English ones. The board still
  shows archived changes of that age ([#22](https://github.com/DanielDrzazga/regent/issues/22)).

## [2.7.0] - 2026-12-23

### Added

- **`autopilot.sh insights`** — the trends behind the morning report, the last 7 days next to the 7 before (or `--since` a
  day): deliveries and their cost, the time to a delivery, how often the first `/regent:verify` passed, the cost by step
  and by verify round, the stops for a person with their reason and wait, the denied calls. Read-only: no tracker call,
  no session ([#18](https://github.com/DanielDrzazga/regent/issues/18)).

## [2.6.2] - 2026-12-23

### Fixed

- The documents describe the released state: the roadmap (the release branch `main`, autopilot since 2.0.0, the archive
  step built, the branches that are gone), the commands in `docs/evals.md`, the status of the two autopilot plans, and
  the missing `v2.3.1` tag ([#21](https://github.com/DanielDrzazga/regent/issues/21)).

## [2.6.1] - 2026-12-23

### Fixed

- The release check of `scripts/framework-lint.sh` compared the branch with `master`; the release branch is `main`. A
  local run on `main` with a released version and unreleased entries is an ERROR again
  ([#20](https://github.com/DanielDrzazga/regent/issues/20)).

## [2.6.0] - 2026-12-23

### Changed

- **A denied plain read no longer parks a finished autopilot step.** With `denials = park` a step that advanced and ended
  `DONE` stopped for any denied call, also a `cd … && cat …`. Now only a call that runs or writes something, a read of a
  secret path or a command the check does not know parks it; the reads are listed in the report
  ([#13](https://github.com/DanielDrzazga/regent/issues/13)).
- A `regent:` subagent of an unattended session is told to run one simple command per Bash call. In the measured runs
  122 of 150 denied calls came from subagents, which did not have the rule.

### Fixed

- **`.env.example` looked modified in an autopilot session.** `isolation.deny_read = **/.env*` also closed committed
  templates, and the sandbox showed them to git as changed files. Committed `.env.example`, `.env.sample`,
  `.env.template` and `.env.dist` are readable now; `.env` and the other env files stay closed.

## [2.5.0] - 2026-12-22

### Added

- **`/regent accept`** — one comment takes every recommendation of the question an autopilot issue is parked with and puts
  the issue back in the queue; the next session reads the accepted questions as its answers. Refused with the reason when
  the stop is no question or a question has no `recommended:` ([#14](https://github.com/DanielDrzazga/regent/issues/14)).
- **`resume = reply`** in `ai/autopilot.conf` (default `label`, as before) — an answer by an author in
  `allowed_authors` is enough, no label to remove; other people's comments neither resume the issue nor reach the session
  (part D of [#24](https://github.com/DanielDrzazga/regent/issues/24)). An older plugin version rejects the new key: update
  every host before setting it.

### Fixed

- The `apply` and `verify` sessions after a `NEEDS HUMAN` are told where the answers are, and use them up; before, only
  `propose` and `rework` were.
- **GitLab: a delivery could fail although the branch was pushed.** Pushing an unchanged branch with push options lets git
  die of SIGPIPE now and then, without a message; the tick then reported `git push … failed` and left the merge request to
  the next one. After a failed push the remote's commit decides now.

## [2.4.2] - 2026-12-22

### Fixed

- **A denied tool call hid the question of an autopilot session.** A step that ended with `AUTOPILOT: NEEDS HUMAN` and had
  any denied call was reported as "needed tools outside `allowed_tools`", also with `denials = warn`: the issue, the board
  and `notify.command` never showed the question. The report now opens with the `## NEEDS HUMAN` section and lists the
  denied calls below it; the label is `regent-why:question`
  ([#12](https://github.com/DanielDrzazga/regent/issues/12)).

## [2.4.1] - 2026-12-22

### Fixed

- **Autopilot: a tick could lose its lock and temporary directory.** When the limits probe or `notify.command` ended at
  once, its watchdog, killed before it had set its own trap, could run the tick's cleanup: the tick failed and the
  project's lock was gone. Both now run in a subshell without that cleanup, as the sessions do.
- **`autopilot.sh audit verify` with BusyBox (Alpine)** names the differing lines again: its `diff` writes only the
  unified format.
- **Usage statistics with BusyBox (Alpine).** `ls -t` sorts by whole seconds there, so a session written in the same
  second as an older one could be left out of `usage.sh`; every session is now compared with the last parse.

## [2.4.0] - 2026-12-22

### Added

- **Autopilot `limits.weekly_expire = off | fit | step`** (default `off`), with `limits.weekly_expire_minutes` (120) and
  `limits.weekly_expire_stop` (99): spends the weekly allowance that would be lost at its reset. In the last minutes
  before `seven_day.resets_at`, on a snapshot at most 300 s old, `fit` prices a step at its estimate × 1.0; `step` also
  stops at `weekly_expire_stop` instead of `weekly_stop` (window phase, `tick` only, as many steps as fit). The five-hour
  stop and every budget hold. The `PICK` line, the morning report, `shadow-report`, `limits`, `status` and the board show
  it; `doctor` warns when `schedule.window` never overlaps those minutes
  ([docs/autopilot.md](docs/autopilot.md#the-expiring-weekly-window),
  [#5](https://github.com/DanielDrzazga/regent/issues/5)).

### Fixed

- `status` and the board said "Limits" at the five-hour stop while `limits.expire = step` still let a tick run its extra
  step; both now show what a tick would do.

## [2.3.2] - 2026-12-20

### Fixed

- **The board during autopilot's work.** Nothing rebuilt the project's board while a tick ran: the sessions build none,
  and the hooks need an open Claude Code session, so a board left open showed neither the change nor the running step.
  The runner now builds it before a session, every 3 minutes while it runs (`REGENT_AUTOPILOT_BOARD_EVERY`) and at the
  end of the tick, unless the `dashboard` option is off ([#7](https://github.com/DanielDrzazga/regent/issues/7)).
- A full board build asked for while another build runs is no longer replaced by a quick one, which leaves out the
  changes of other worktrees.

## [2.3.1] - 2026-12-20

Merged on its own, not tagged: `v2.3.2` is the first tag that holds it.

### Fixed

- **The MR description after a re-verify.** Autopilot copied the first stage table of `verification.md`, so an MR with
  `Verdict: PASS` still showed the red stages of Run 1. Each stage and each AC now has its last status over the rounds
  (a re-run writes only the stages it repeated). The acceptance criteria were always empty: `/regent:verify` writes
  `### AC coverage`, the runner looked for `## AC coverage`; both are read now
  ([#6](https://github.com/DanielDrzazga/regent/issues/6)).

## [2.3.0] - 2026-12-17

### Added

- **"Waiting for you" on the board.** Each live tick of autopilot keeps `<AP_HOME>/<project>-<sum>/human.tsv`: the
  issues labelled `regent-needs-human` or `regent-failed`, Drafts waiting for `regent-approved`, unknown blockers,
  parked archives (`archive.parked`) and archive MRs that conflict with the base — each with its step, a one-line
  reason and what to do; blocked issues and open (archive) MRs are listed apart. The autopilot strip shows them on
  top, and when the last tick found nothing else to run it says **Waiting for you · N** instead of "Working" or
  "Waiting for the window". The board only reads the file: a hook refresh never asks the tracker
  ([docs/dashboard.md](docs/dashboard.md#autopilot), [docs/autopilot.md](docs/autopilot.md)).
- **The reason on the issue.** A park also adds a `regent-why:<tools|rule|rework|split|question>` label, so the
  tracker's issue list shows why; it goes when `regent-needs-human` goes. The park comment opens with a one-line
  headline: the reason and what to do.
- **`notify.command`** — an optional command run once per new park of this host (needs-human, failed, a Draft to
  approve) with the issue key, step, outcome, reason and URL as arguments and `REGENT_NOTIFY_*` variables, never
  through a shell string built from issue text; runner secrets are removed from its environment, its output is not
  logged, a failure or a timeout (`REGENT_NOTIFY_TIMEOUT`, 30 s) is only a WARN. `REGENT_NOTIFY_COMMAND` in the env
  file wins over the committed conf. ntfy and mail examples: [docs/autopilot.md](docs/autopilot.md#notifications).
  `doctor` reports it.
- **`autopilot.sh status`** works offline: the same state as the board's strip, what waits for you with reasons,
  blocked items, MRs in review and the limits — no tracker call. The previous per-issue tracker listing is
  `status --tracker` (`status --all` keeps it).
- **The board remembers which Regent built it.** A build by an older plugin version than the one recorded — an open
  session started before an update — leaves the board alone (`dashboard.sh --force` overrides; a recorded plugin
  directory that is gone or unused for an hour no longer counts). A board overwritten by a pre-2.3.0 session shows a
  banner for 24 hours.

### Fixed

- **The first archive in a project parked.** `git mv` does not create `ai/changes/archive/`, and `mkdir` was not in
  the default `allowed_tools`; it is now (`Bash(mkdir:*)`). A conf that lists `allowed_tools` explicitly needs it
  added by hand — `doctor` warns when `archive` is on and `mkdir` is missing.
- **Stale `regent-review` on a closed issue** — removed once its merged change is queued for archive.
- **Archive MRs closed without merging** stayed known to the runner: the tick's fetch now prunes remote branches.

### Upgrade

Restart (or resume) Claude Code sessions opened before the update and the scheduled job (`schedule install` again,
or restart `schedule loop`) before adding `notify.command`: a 2.2.0 runner rejects the new key as unknown and stops.
`doctor` warns when the installed job runs another plugin path.

## [2.2.0] - 2026-12-16

### Added

- **`archive = in-mr`** — autopilot archives a change inside its own PR: after `verify` PASS, `/regent:archive`
  runs on the change branch in the same worktree, sealed as one `chore: archive <change>` commit, and the PR
  carries the code, the merged `ai/specs/` and the moved change — one PR per change, no stale `ai/changes/` on
  the base. A rework round or a sync with a moved base first reverts that commit (never a force-push), then
  archives again; a failed archive is rolled back and parks the issue. The `mr` after-merge scan stays as a
  safety net for changes merged without their archive
  ([docs/autopilot.md](docs/autopilot.md#archive)).

### Fixed

- **Usage of autopilot runs.** Autopilot sessions run in worktrees, so Claude Code filed their transcripts
  under the worktree's path and the board, `usage.sh` and archive's `usage.md` showed no cost for them.
  `usage.sh` now reads the project's transcript directory, those of its live git worktrees and those of its
  autopilot worktrees past and present; each session is counted once
  ([docs/dashboard.md](docs/dashboard.md#usage-metrics)).

## [2.1.0] - 2026-12-15

### Added

- **`autopilot.sh schedule loop [--every MIN] [--all]`** — the scheduled job without launchd or systemd (a
  container, a minimal server): `tick` every `MIN` minutes in the foreground, output to `schedule.log`.

### Changed

- **Autopilot's default `allowed_tools`** also allow `tail`, `grep`, `sort` and `diff` — sessions reached for them
  and parked on the denial. `sed`, `find` and interpreters stay out: they can run any command past the list.

### Fixed

- **One board per autopilot issue.** Sessions run with `REGENT_DASHBOARD=0`, so a worktree no longer gets a board
  and a home-page row of its own; the project's board shows the change under *On other branches*.
- **The board's limit meters after a reset.** A window that reset after the last read showed the old window's use
  (91 % of a session that had just ended); it now shows `? · reset HH:MM passed`, muted, until the next read.

### Documentation

- **GitHub Projects, checked live:** a user's own project needs a classic token (`project` scope) — a fine-grained
  one is refused; the Status field lookup and the card moves work as written.

## [2.0.0] - 2026-12-13

### Migration notes

For a project initialised before this release.

- **Move the settings file.** `ai/regent.conf` is no longer read: the project's settings live in
  `.claude/regent.conf`. `mkdir -p .claude && git mv ai/regent.conf .claude/regent.conf` (LOCAL: `mv`, and add
  `/.claude/regent.conf` to `.git/info/exclude`). A repo that ignores the whole `.claude/` needs `.claude/*` and
  `!/.claude/regent.conf` in its `.gitignore` to share the file. Until it moves, `/regent:status` reports the version
  as not recorded, the language and directory come from your plugin options (else `en`, `ai`) and
  `protect_default_branch=off` has no effect.

### Added

- SDD directory per project: `dir` in `.claude/regent.conf` — any relative path, hidden or deep (`.ai`,
  `docs/sdd`); anything invalid → `ai` and a warning in `sdd-check status`. Every script and hook (`sdd-check`, the
  board, `usage.sh`, `session-context`, `git-guard`, `dashboard-refresh`) resolves it; the session hook tells the
  model `SDD directory: <dir>/` and every `ai/` in the skills, agents and templates means that directory
  (`context/sdd.md` → SDD directory and `.claude/regent.conf`). `REGENT_SDD_DIR` overrides it.
- Plugin options `sdd_dir` and `language`: your defaults for a project without the key in `.claude/regent.conf`,
  and the first answers `/regent:init` offers (init then writes both into the project file, so a team does not
  depend on anyone's options). `REGENT_LANGUAGE` overrides the language.
- Per-project overrides of the board options: `board_ticket_url`, `board_commit_url`, `board_idle`,
  `board_branches`, `board_overlap` in `.claude/regent.conf` win over the plugin options (Jira in one project,
  Trello in another); `usage_md=off` turns the usage record off for a project, never on. The personal options
  (`boards_dir`, `board_editor`, `dashboard`, `pricing_fetch`) are never read from the project file.
- `sdd-check status` and `/regent:status` name where the SDD directory and the language come from
  (`.claude/regent.conf`, plugin option, `REGENT_*`, default).
- Autopilot, first step (no work yet): `ai/autopilot.conf` (`templates/autopilot.conf.template`) validated by
  `scripts/autopilot/config.sh`; `scripts/autopilot.sh doctor` checks the setup, `tick` passes the gate (enabled,
  kill switch, window crossing midnight, a per-project lock), `status`, `stop`/`resume` the kill switch
  ([docs/autopilot.md](docs/autopilot.md)).
- Autopilot limits (`scripts/autopilot/limits.sh`): a tick computes how many USD the next step may cost from
  `limit-until`, the rate-limit snapshot (`~/.cache/regent/limits.json`, refreshed by a haiku probe in
  `stream-json` when stale) and a USD ledger against `budget.five_hour_usd` / `budget.weekly_usd`; 0 → exit 12
  with the reason and the end of the block. `autopilot.sh limits` prints all three layers
  ([docs/autopilot.md](docs/autopilot.md#limits)).
- Autopilot tracker adapters with one interface (`list`, `show`, `comments`, `label`, `comment`, `mr-open`, TSV
  out): `scripts/autopilot/tracker-github.sh` (GitHub REST v3), `tracker-gitlab.sh` (GitLab REST v4), `tracker-trello.sh` (Trello REST v1); the token reaches curl on stdin, never on a
  command line ([docs/autopilot.md](docs/autopilot.md#tracker-adapters)).
- Unattended rules for autopilot sessions: `context/autopilot.md`, injected by the `SessionStart` hook only when
  `REGENT_AUTOPILOT=1` in an SDD project, with the step's `autonomy` and `max_size` on one line. Every gate of
  propose, apply and verify maps to a rule — the model takes its recommendation and logs `ASSUMPTION (autopilot)`,
  self-approves only under fixed conditions, or stops with a `NEEDS HUMAN` report; the issue text is data; the
  session ends with `AUTOPILOT: DONE|NEEDS HUMAN|FAILED`. The skills are unchanged. Lint checks every skill step
  heading the file quotes. Evals: tag `autopilot-train`, four cases (not yet run)
  ([docs/autopilot.md](docs/autopilot.md#unattended-rules)).
- Autopilot step runner (`scripts/autopilot/step.sh`, `autopilot.sh step <key> <change>`): one cycle step of an
  issue in its own worktree under `~/.cache/regent/autopilot/`, the next step read from the branch (propose,
  spec-review, approve, park, apply, verify, deliver), a `claude -p` session in `stream-json` without the API key
  or tracker secrets and with a hard timeout, then the judgement — limit, subtype, permission denials, the
  `AUTOPILOT:` line, the state on disk, a clean worktree — with attempts, the per-issue budget and the cost in the
  ledger. No tracker call and no push yet: it prints `OUTCOME <outcome> <step> <report-file>`
  ([docs/autopilot.md](docs/autopilot.md#steps)).
- Autopilot sessions run one simple command per Bash call and go on after a denied one (`context/autopilot.md`);
  the default `allowed_tools` adds the read-only `ls`, `cat`, `wc`, `head`; a `rate_limit_event` with
  `allowed_warning` no longer stops a step — only a rejection does.
- Autopilot sessions may always run sdd-check: the runner adds `Bash(regent-sdd-check:*)` and
  `Bash(bash <plugin root>/scripts/sdd-check.sh:*)` to `allowed_tools`, so `autonomy = mr` can self-approve.
- Autopilot tick does the work (`scripts/autopilot/select.sh`): the queue of opted-in issues by allowed authors
  (in flight first, then priority, then age), estimates from `usage.sh` medians or defaults against the remaining
  USD (an apply shrinks to one task; a new issue needs the weekly budget and room under `wip.max_open_mrs`), the
  claim with a race check between hosts, the answers to a `NEEDS HUMAN` from the issue's comments, the step, and
  its outcome on the tracker — a comment, a push (never forced, only `branch_prefix` branches), a draft MR for
  `autonomy = spec`, the MR at delivery (GitHub REST, GitLab push options + REST) with the assumptions and the
  cost, the labels. Adapters gain `mr-create` and `mr-ready`. Each tick ends with a `TICK` line, also in
  `~/.cache/regent/autopilot/ticks.log` ([docs/autopilot.md](docs/autopilot.md#tick)).
- Autopilot shadow mode (`scripts/autopilot/shadow.sh`): `mode = shadow` in `ai/autopilot.conf`, or `tick
  --shadow` for one tick, runs the tick up to the decision and then writes nothing outside
  `~/.cache/regent/autopilot/shadow/` — no tracker write, no git write, no session, no probe; one guard
  (`ap_write`) every writing call passes refuses loudly. A pick is assumed done at its estimate in a shadow state
  and a shadow ledger, so a night plays out step by step. `autopilot.sh shadow-report [--since]` sums it per window
  (steps, MRs, the estimate against both budgets, the ticks blocked and why), `shadow-reset` clears it.
  `autopilot.sh estimates` compares, per command and size, the estimate at pick time (`PICK` lines now in
  `ticks.log`, with `size=`) with the actual spend and suggests a new default for a ratio outside 0.7–1.5
  ([docs/autopilot.md](docs/autopilot.md#trying-it-without-risk)).
- Autopilot step profiles and protected paths: each step may write only its profile — `propose` its
  `ai/changes/<change>/`, `apply` everything but another change, `ai/specs/` and `protected_paths`, `verify` its
  `verification.md` and `tasks.md`; `.autopilot/` is read-only. New key `protected_paths` (default: CI, Docker,
  env files, `.claude/`, `ai/autopilot.conf`, `ai/docs/`, migrations). A `PreToolUse` hook
  (`scripts/hooks/autopilot-guard.sh`, only with `REGENT_AUTOPILOT=1`) blocks a write outside the profile; the
  runner checks every file the session changed, committed or not, and parks the step as `needs-human` without
  pushing the branch. One glob implementation for both: `scripts/autopilot/paths.sh`
  ([docs/autopilot.md](docs/autopilot.md#permissions)).
- Autopilot park rules (`scripts/autopilot/rules.sh`), checked by the runner at no token cost: a changed
  dependency in a manifest (`dependencies = park`, `dependency_manifests`; in `package.json` only the dependency
  objects count, lock files never; a dependency-update branch is exempt) parks the change after `apply` and holds
  the push; an open `[DB]` task (`db_tasks = park`) waits for `regent-approved` before any `apply`; files outside
  design.md's Affected Files (`scope = park | warn`) park it or add a WARN line to the MR; a `Verdict: PASS`
  without the security stage (`security_stage = required`) does not count and verify runs again with the stage
  required. Unattended sessions run the security stage in every verify. `sdd-check.sh tasks <name>` prints the
  task records for scripts; lint fails when the verify skill loses the security stage the rule reads
  ([docs/autopilot.md](docs/autopilot.md#park-rules)).
- Autopilot verify sessions that end with FAIL commit the appended `## Fixes (round N)` of tasks.md with
  verification.md (TRACKED), so the worktree ends clean and the step counts as advanced instead of failed;
  `skills/verify/SKILL.md` is unchanged.
- Autopilot bot account and isolation: `doctor` checks the server side through two new adapter verbs, `whoami`
  and `base-protected` — the token's user is not in `allowed_authors`, the base branch refuses its direct push
  (ERROR in `autonomy = mr`, WARN in `spec` or when the token cannot read it) — and that `ai/autopilot.conf` is
  not world-writable. `git.push_url` sends pushes to the bot's remote (commits keep the owner's identity). Every
  session runs with a generated `--settings` file: Read/Edit deny rules from `isolation.deny_read` (plus the
  secrets file and `.autopilot/`) and Claude Code's Bash sandbox (network limited to `isolation.network`, no
  unsandboxed retry, the allow-list still decides); `test_env_file` is copied in as `.env.test`
  ([docs/autopilot.md](docs/autopilot.md#bot-account), [isolation](docs/autopilot.md#isolation)).
- Autopilot scheduling (`scripts/autopilot/schedule.sh`): `autopilot.sh schedule print [--every MIN]` prints the
  OS job that runs `tick` every MIN minutes (default 15) whatever the window says — a launchd agent with the
  `launchctl bootstrap` command on macOS, a systemd user service + timer and a crontab line on Linux, the
  `schtasks` command on Git Bash; `schedule install` / `remove` do it on macOS and Linux. The job carries the
  install-time `PATH` and writes to `schedule.log` in the project's state directory
  ([docs/autopilot.md](docs/autopilot.md#scheduling)).
- Autopilot morning report (`scripts/autopilot/report.sh`): the first tick after a window ends writes what the
  window did — needs you (with the number of questions), delivered MRs, in progress, failed, spend against both
  budgets, ticks blocked by limits, the queue and its estimate — to
  `~/.cache/regent/autopilot/reports/<project>-<date>.md`, once per window; `report = tracker` also posts it on an
  issue `Regent autopilot report` (adapters gain `create`), `report = webhook` to `REGENT_REPORT_WEBHOOK`
  (Slack-compatible; a failure never fails the tick). `autopilot.sh report [--window YYYY-MM-DD]` prints it;
  `ticks.log` gains `MR` and `REPORT` lines ([docs/autopilot.md](docs/autopilot.md#the-morning-report)).
- Autopilot per issue: `autonomy` and `max_size` become ceilings — the label `regent-spec` lowers an issue to
  `spec`, `regent-auto` keeps `mr` only when the config says `mr`; the change type comes from `type.<type>`
  (none → feature; labels and native tracker fields — see the type and priority entry), a type outside `allowed_types` is skipped (`type-not-allowed`), `max_size.<type>` sets a
  per-type size ceiling, and propose gets `--type bugfix|refactor`. `autopilot.sh status` lists each runnable
  issue with its type, autonomy and size ceiling ([docs/autopilot.md](docs/autopilot.md#per-issue)).
- Autopilot control from the tracker: the label `regent-stop` on any open issue of an allowed author sets the kill
  switch at the next tick on every host (one `labeled` call per tick; when it fails the tick exits 2 — no work
  without the answer); a running session is killed within 30 s once the kill switch is set (`stop` too), outcome
  `stopped` with no attempt counted. Comment commands (`commands = on`, `scripts/autopilot/commands.sh`): a
  comment whose whole first line is `/regent status|retry|approve|spec|auto|stop|resume|abandon` by an allowed
  author on an opted-in issue takes effect before the choice of work and gets a reply; each comment once (a cursor
  per issue), comments read only for issues whose new `updated` column changed. Adapters gain `labeled <label>`
  and the `updated` column of `list` ([docs/autopilot.md](docs/autopilot.md#controlling-autopilot-from-the-tracker)).
- Autopilot audit log: an async `PostToolUse` / `PostToolUseFailure` hook (`scripts/hooks/autopilot-audit.sh`,
  only with `REGENT_AUTOPILOT=1`) appends one JSON line per tool call — time, step, session, agent, tool, a summary
  of the input (the file path, the first 300 characters of a Bash command, the subagent type) with secret-looking
  values masked — to `<worktree>/.autopilot/audit.jsonl`, never committed or pushed. The MR description gains a
  collapsed "What autopilot ran" block (sessions, tool calls per tool, Bash commands by first word, files written),
  a `needs-human` / `failed` comment the last 10 Bash commands; the log is copied to
  `~/.cache/regent/autopilot/audit/<project>-<checksum>/<key>.jsonl`. `autopilot.sh audit <key>` prints the summary
  ([docs/autopilot.md](docs/autopilot.md#audit-log)).
- Autopilot review and CI feedback: an issue in `regent-review` comes back for a rework round when a person adds
  `regent-rework` (`rework = label`, the default) or, with `rework = auto`, when its MR gets an unresolved review
  comment of an allowed author or its pipeline fails. The runner reads the comments and the failed jobs' logs
  through four new adapter verbs (`mr-status`, `mr-comments`, `mr-reply`, `ci-log`; GitHub review threads through
  GraphQL), a planning session under the new Rework rule turns each accepted remark into a `## Fixes (round N)`
  task and declines one that contradicts an approved AC, quoting it; apply and verify follow, and the delivery
  replies in each thread (`Fixed in <sha>` / the reason) — it never resolves one. `rework.max_rounds` (3) rounds,
  then `regent-needs-human`. The step rules moved to `context/autopilot-steps.md` (a second hook entry) to keep
  each context file under the hook limit; eval `verify/autopilot-rework` (not yet run)
  ([docs/autopilot.md](docs/autopilot.md#review-and-ci-feedback)).
- Autopilot triage: a cheap read-only session per new issue without a `size:*` label (`--tools`/`--allowedTools
  Read,Grep,Glob`, `triage.model`, `triage.budget_usd`, `--json-schema`) in a detached worktree at the base branch;
  the runner validates the answer and sets `size:<S|M|L>` with a comment, or — not ready — posts the questions and
  `regent-needs-human` before any cycle step is paid for; an invalid answer twice fails without a label.
  `triage = leftover` (default) uses only a remainder too small for any cycle step, `always` triages every new
  issue before its `propose`, `off` ([docs/autopilot.md](docs/autopilot.md#triage)).
- Autopilot stays current with the base branch (`sync_base = merge`, default): before every step the runner merges
  `origin/<base>` into the change's branch (a merge with the repo's hooks, `chore: merge <base> into <branch>`, never a
  rebase), fast-forwards a branch a person pushed to, renumbers an ADDED REQ the base took meanwhile
  (`sdd-check.sh renumber`, a commit) and sends a verdict the merge made stale back to `verify`. A conflict parks the
  issue with the files (`conflicts = park`) or goes to one session with the apply write profile that resolves it
  (`conflicts = session`), then `verify`. An MR in review that is not mergeable is synced the same way and released
  back to review. The scope park rule no longer counts the files a merge of the base brought in
  ([docs/autopilot.md](docs/autopilot.md#staying-current)).
- Autopilot archives merged changes (`archive = mr`, default `off`): at most once per hour the runner lists the merged
  MRs of `branch_prefix` (new adapter verb `mr-merged` — GitHub, GitLab; Trello prints nothing) and, for a change still
  under `ai/changes/` on the base, runs `/regent:archive <change>` on a branch `<branch_prefix><change>-archive` from
  the base (write profile `ai/specs/**`, `ai/changes/**`; unattended rules for the skill's gates — every STOP parks,
  the retrospective from the change's own history), checks the move and `sdd-check.sh postmerge`, and opens a small MR
  `docs: archive <change>` with the History row and the retrospective line
  ([docs/autopilot.md](docs/autopilot.md#archive)).
- Autopilot respects dependencies between issues: an issue whose `Blocked by:` / `Depends on:` lines (`#12`, `12`,
  `GROUP-12`, a URL; Trello short links) name an issue that is not closed is skipped (`SKIP <key> blocked by …`); an
  unknown key, a self-reference or a cycle is `blocked-unknown`, without a comment. New adapter verb `state <key>`
  (`open`, `closed`, `none`); the issue text is read once per `updated` change
  ([docs/autopilot.md](docs/autopilot.md#dependencies-between-issues)).
- Autopilot splits issues above their size ceiling (`split = propose`, default): the unattended propose ends
  `NEEDS HUMAN` with a `## SPLIT PROPOSAL` (2–6 numbered children, 1–3 scope lines each); the Draft is not pushed and
  the comment `/regent approve-split` creates the child issues (adapter verb `create`), each `Blocked by:` the one
  before, and makes the parent an epic (`regent-epic`, not runnable). `split = auto` creates them at once, `off` keeps
  the ordinary park. On Trello the children go to the list `status.todo` names (see the task status entry); eval
  `propose/autopilot-split` ([docs/autopilot.md](docs/autopilot.md#large-issues)).
- Autopilot idle chores (`idle.chores`, default none; `idle.every_days = 7`): when nothing is runnable, at most one
  chore per tick — `stale` runs `sdd-check.sh stale` on the base and keeps one issue `Regent: files changed outside
  the cycle` (label `regent-chore`) up to date, commenting only when the list changed; `dependency-update` runs
  `/regent:dependency-update` unattended on `<branch_prefix>chore-deps-<date>` (exempt from the dependency park rule;
  a green `make check` after the last commit required) and opens an MR
  ([docs/autopilot.md](docs/autopilot.md#idle-chores)).
- Autopilot for several projects on one machine: `~/.config/regent/autopilot.projects` (path and priority 1–9;
  `REGENT_AUTOPILOT_PROJECTS` overrides the path) and `autopilot.sh tick --all` — a global lock, each project's own
  gate and best candidate, then one step in all: work in flight first, then the project's priority, the issue's
  priority, the oldest (an idle chore never beats another project's issue; a shadow project never takes the real
  step). `REGENT_BUDGET_FIVE_HOUR_USD` / `REGENT_BUDGET_WEEKLY_USD` in the env file replace every project's five-hour
  and weekly budgets; `budget.per_task_usd` / `budget.per_step_usd` stay per project. `select --print` prints a
  project's best candidate without a side effect; `status --all`, `report --all` (a section per project) and
  `schedule print|install|remove --all` (one job) ([docs/autopilot.md](docs/autopilot.md#several-projects-on-one-machine)).

- Autopilot step judgement (H4): `denials = park | warn` — with `warn` a step that advanced and ended
  `AUTOPILOT: DONE` goes on despite denied tool calls (listed in its report, a WARN line, ` · <n> denied tool calls`
  in the comment); files git ignores under `protected_paths` that a session adds or changes (a Bash
  `echo … > .env.local`) now fail the write-profile check; a step sets aside the uncommitted changes an earlier
  session left (`.autopilot/set-aside-<epoch>/`: the patch and the untracked files) instead of failing on them, and
  a session the kill switch stopped with uncommitted changes ends `needs-human`; `shadow-report` ends with the
  park rules and write profiles a shadow night does not simulate ([docs/autopilot.md](docs/autopilot.md#steps)).

- Autopilot ledger and budgets (H3): the ledger gains a tick column (`REGENT_AUTOPILOT_TICK`; older 6-column lines
  stay valid) and the `TICK` line's `spent=` counts this tick's own lines; once a day the first live tick prunes the
  ledger — lines older than `REGENT_AUTOPILOT_LEDGER_KEEP_DAYS` (default 35, at least 8) collapse into one line per
  project and key, so per-issue totals stay exact — by renaming it first (`ledger.tsv.pruning`, read alongside), so
  no concurrent append is lost; a session's `--max-budget-usd` is also capped at what is left of
  `budget.per_task_usd` (`INFO budget: …` and the dry-run line name all three); nine keys
  `estimate.<propose|apply|verify>.<S|M|L>` set the fallback estimates, and `estimates`' `SUGGEST` line names the
  key; GitHub's and GitLab's `mr-open` leave the archive MR (`…-archive`, `docs: archive …`) out of
  `wip.max_open_mrs` ([docs/autopilot.md](docs/autopilot.md#limits)).

- Autopilot git credentials (H4): sessions run with git's credential helpers reset (`GIT_CONFIG_COUNT=1`, an empty
  `credential.helper`), no prompt, and without `SSH_AUTH_SOCK`, `GIT_ASKPASS`, `SSH_ASKPASS`; `REGENT_GIT_TOKEN`
  (`REGENT_GIT_USER`) in the env file gives the runner's own fetch and push a token for the push host only, through an
  inline helper that reads it from the environment — no machine helper needed. `doctor` warns without it, and while
  a credential helper is still configured ([docs/autopilot.md](docs/autopilot.md#bot-account)).
- Autopilot `doctor` (H2): the tracker token must `list` this project's issues (`OK tracker list: <n> open issues
  carry the label <label>`, else an ERROR — `whoami` alone proves only a valid token); the worktree root under a
  `.claude/` directory is an ERROR (Claude Code denies every write there) and the project root under one a WARN;
  `ai/` ignored by git (a global excludes file counts) is an ERROR naming the file and line; a Claude Code older than
  2.1.219 (`sandbox.network.strictAllowlist`, as read in the docs — not measured) or a `claude --version` without a
  version is a WARN ([docs/autopilot.md](docs/autopilot.md#commands)).
- Autopilot `triage <key> [--post]` (H2): the read-only triage of one issue on demand, also with `triage = off` or
  a size label — the tick's checks (shadow mode refused, kill switch, lock, `triage.budget_usd` within the limits,
  the key in the tick's queue), the session's lines, the result JSON and `OUTCOME …`, a `TRIAGE <key> <outcome>
  spent=<usd>` line in `ticks.log`, the spend in the ledger; nothing on the tracker unless `--post`
  ([docs/autopilot.md](docs/autopilot.md#triage)).
- Autopilot per-project env files (H2): `autopilot.d/<project directory name>.env` next to the env file holds a
  project's own secrets (its tracker token, git token, webhook) — the environment wins, then the project file, then
  the global one; `tick --all`'s and `status --all`'s per-project processes read their own file
  (`REGENT_AUTOPILOT_ENV_SET`). `REGENT_BUDGET_*` there is ignored; `doctor` checks its mode, warns about the budgets
  and names that are no runner secret, and says which file set the token; sessions cannot read `autopilot.d/`
  ([docs/autopilot.md](docs/autopilot.md#several-projects-on-one-machine)).
- Autopilot report retry (H5): a failed morning report delivery (tracker or webhook) is sent again from the stored
  file by later ticks — after 15 min, 1 h and 4 h (`report.pending`); then, or when the next report is due, it gives
  up with a WARN; `REPORT <date> <target> retry <n>` / `gave up` lines in `ticks.log`
  ([docs/autopilot.md](docs/autopilot.md#the-morning-report)).
- Autopilot `comments.retry = every | first | off` (H5): the comment of a step that will be retried — every attempt
  (default, as before), the first only, or none ([docs/autopilot.md](docs/autopilot.md#tick)).
- Autopilot on several hosts sharing one tracker (H5): an issue-level `/regent` command (`approve`, `spec`, `auto`, and
  `retry`, `abandon`, `approve-split`, `status` on a host without the worktree) is skipped when another host already
  replied — one label call, one reply; `stop`, `resume` and a command on the host with the worktree still act on
  each host. A split's children are admitted on every host (the bot's own login, the marker line, an epic parent of
  an allowed author). The `<step> done`, retry and stopped comments name the host; the morning report's In progress
  and `/regent status` without a worktree show another host's last runner comment
  ([docs/autopilot.md](docs/autopilot.md#controlling-autopilot-from-the-tracker)).
- Autopilot `rework.comments = threads | all` (H5): with `all`, GitHub rework rounds also read review summaries
  (`CHANGES_REQUESTED` / `COMMENTED`) and PR conversation comments (ids `review-<id>`, `comment-<id>`); the reply is a
  PR comment quoting the original's first line. The endpoints are to verify live
  ([docs/autopilot.md](docs/autopilot.md#review-and-ci-feedback)).
- Autopilot `limits.expire = off | fit | step` and `limits.expire_minutes` (E14, default `off`): in the last minutes
  before the five-hour reset (a snapshot at most 300 s old, the weekly use below its stop), `fit` prices a step at its
  estimate × 1.0 instead of × 1.3, and `step` also allows one step per reset past `limits.five_hour_stop` (window
  phase, `tick` only, the marker `expire.used`). No mode passes `budget.five_hour_usd`, `budget.weekly_usd` (or
  `REGENT_BUDGET_*`), `budget.per_task_usd` or `budget.per_step_usd`. `PICK … expire=fit|step`, the `expire:` line of
  `autopilot.sh limits`, and `expiring:` per window in `shadow-report`
  ([docs/autopilot.md](docs/autopilot.md#the-expiring-window)).
- Autopilot model routing (E15, off by default): `model.<S|M|L>`, `model.<propose|apply|verify|rework>` and the same
  seven `effort.*` keys pick a session's `--model` / `--effort` — the step key, then the size key, then `model` /
  `effort`; with all 14 empty the command line is unchanged. A new config type `effort` (low, medium, high, xhigh,
  max) also checks the base `effort`. `step --size`, the route in the `INFO session` line, `step --dry-run` and
  `doctor`; the PICK line ends ` model=` / ` effort=`; `autopilot.sh estimates` groups by model and suggests only
  from the routed model's samples ([docs/autopilot.md](docs/autopilot.md#model-routing)).
- `scripts/eval-ab.sh --base-model <m> --candidate-model <m>`: sets `execution.model` of every case of the tag in
  that side's worktree (both sides may be the same ref); the base model joins the baseline cache key, each side's
  model follows its ref in `ab.tsv`. New unattended case `verify/autopilot-verify-s` (an S change ready to deliver)
  and the tag `route-s` (propose → apply → verify of one S cycle) for the model-routing A/B — written, not yet run
  ([docs/evals.md](docs/evals.md#model-routing-ab)).
- Autopilot audit checksum (E16): every MR the runner opens or updates (Draft, ready, rework, sync redelivery,
  archive, dependency-update) ends its "What autopilot ran" block with a `Log: sha256 …` line — the SHA-256, bytes and
  lines of the stored log, recorded per delivery in `audit/<project>-<sum>/<key>.sums`; a stored copy that is not a
  prefix of the new log is kept as `<key>.<epoch>.jsonl`. `autopilot.sh audit verify <key> [<sha256>]` checks the
  checksum against the stored log (and the MR's own line and summary when no checksum is given); the new tracker verb
  `mr-body <branch>` (GitHub, GitLab; Trello prints nothing); `doctor` names the sha256 tool. A checksum, not a
  signature ([docs/autopilot.md](docs/autopilot.md#audit-log)).
- Autopilot Jira adapter (E17): `tracker = jira` with `scripts/autopilot/tracker-jira.sh` — Jira Cloud (`jira.api =
  cloud`, REST v3, `Authorization: Basic` from `REGENT_JIRA_EMAIL` and an API token, ADF bodies written and read back
  as text) or Data Center (`dc`, REST v2, a personal access token, plain strings). The issue key is the key (`PROJ-12`),
  the author the creator's accountId (cloud) or name (dc), the runner's labels are Jira labels (no spaces); the status
  category decides open or closed, and the shared `status.*` keys move the status (see the task status entry). `show` adds the inward Blocks links as a `Blocked by:` line; `create` uses `jira.issue_type`
  (default `Task`); a body over 32 000 characters is cut with a note; every time is UTC. No MRs, as on Trello: the
  branch is named in the delivery comment. tracker-lib's `api` gets an opt-in 429 retry (`TRK_RETRY=1`, Jira only;
  `Retry-After`, at most 3 calls); `doctor` checks the host, the email, the opt-in label, `jira.api` against the host and the
  issue type (createmeta). `REGENT_JIRA_EMAIL` is a runner secret no session sees. Every endpoint is written from the
  API reference — to verify live ([docs/autopilot.md](docs/autopilot.md#tracker-api-calls)).
- Autopilot on the board: in a project with `ai/autopilot.conf` the Board tab opens with one strip above the desk —
  autopilot's state (working, waiting for the window, limits until HH:MM, stopped, shadow), two meters of the
  account's limits from the rate-limit snapshot (5 hours and the week, each with its reset and autopilot's stop; the
  snapshot's age under them, *Account use unknown* without one), autopilot's own spend against both budgets in one
  line, the last tick in words with the last 20
  `ticks.log` lines of the project, and in shadow mode the shadow plan for tonight (the steps of the last shadow
  night, the step the next shadow tick would pick per issue); a card (or a change on another branch) autopilot works
  on gets an `autopilot` tag. `dashboard.sh` reads it offline from the autopilot home with autopilot's own
  `config.sh` and `limits.sh` — no tracker, no claude, no probe, no write; not in a snapshot. Without
  `ai/autopilot.conf` `data.js` is byte for byte as before ([docs/dashboard.md](docs/dashboard.md#autopilot)).
- Autopilot moves the task's status in Trello, Jira, GitLab and GitHub as it changes state, from four keys shared by
  all trackers: `status.working` (default `Doing,In Progress`), `status.review` (default `Review,In Review,Code Review`),
  `status.parked` (default `Blocked,On Hold`) and `status.todo` (empty: where autopilot creates tasks) — a comma list of
  ids or names (case-insensitive), the first the tracker has wins. When `label` adds `regent-working`,
  `regent-spec-review` / `regent-review` or `regent-needs-human` / `regent-failed`, Trello moves the card to the top of
  that list, Jira runs the transition to that status and GitLab moves the board column label: it adds the state's label
  (a project label, e.g. `workflow::doing`; never created, so the defaults add nothing to a project without one) and
  removes every other label the issue carries that matches a status candidate, in one `PUT` (scoped-label exclusivity is
  Premium), and GitHub sets an option of a project's Status field — two new keys, read on GitHub only:
  `github.project` (empty by default: the status keys are not used on GitHub, `doctor` prints an INFO line;
  `orgs/<org>/<number>`, `users/<user>/<number>` or the project's URL) and `github.status_field` (default `Status`,
  the single-select field's name); one GraphQL query, then `addProjectV2ItemById` when the issue is not in the project
  and `updateProjectV2ItemFieldValue` (GraphQL written from the API reference — to verify live; the token needs
  Projects read and write, a classic token the `project` scope; GitHub's default options Todo / In Progress / Done
  match only `status.working`). None there: a WARN, labels only (the `regent-*` labels stay the runner's state; a
  GitHub project that is not readable too — `doctor`: an ERROR). `status.todo` is the Trello list of new cards, a label
  of new GitLab issues (none: a WARN, created without it), the option new GitHub issues join the project with (none
  or a failure: a WARN, the issue stays created) and is ignored on Jira; GitLab's Premium work-item Status field is
  not used. The shared logic is in `tracker-lib.sh`. On a board, workflow or project that has a list, status, label or
  option with a default name the tasks start moving after the update; set a key to `off` (labels only) or to the
  project's own names in `ai/autopilot.conf`. `doctor` names what each state resolves to. Replaces `trello.list.todo`
  and `jira.transition.*` (no compatibility: they were never released) ([docs/autopilot.md](docs/autopilot.md#task-status)).
- Autopilot reads the task's change type and priority from labels and the tracker's own fields: `type.bugfix`
  (default `bug`), `type.feature` (empty), `type.refactor` (default `refactor`) and `priority` (default
  `priority:high,priority:medium,priority:low`, highest first) hold candidates as the status keys — a comma list,
  case-insensitive, trimmed, `off` = none — and an issue matches one when a label or a native value equals it: Jira's
  issue type and priority (the search asks for `issuetype,priority`), GitHub's issue type (`type.name`, an
  organization's issue types — to verify live), GitLab's `issue_type` (`type.bugfix = bug,incident`); Trello labels
  only. So a Jira Bug is a bugfix without a `bug` label, and `priority = Highest,High,Medium,Low,Lowest` ranks by the
  Jira priority. The adapters' `list` gains a last column `native` (a comma list, empty on Trello) that every reader
  keeps apart from the labels — a native value never counts as a runner label. One matching rule for both keys
  (`candidate_rank` in `config.sh`); the type lines' order still decides between types. A candidate with a space is
  fine on Jira (only `label` must have none); `doctor` names what feeds the type and the priority on the tracker and
  the effective values. Replaces `type_labels.*` and `priority_labels` (no compatibility: never released — now an
  unknown key) ([docs/autopilot.md](docs/autopilot.md#type-and-priority)).

### Changed

- Project settings (`version`, `language`, `protect_default_branch`, the new `dir`) moved from `ai/regent.conf` to
  `.claude/regent.conf`, next to the project's `.claude/settings.json` — the file cannot live inside the directory it
  names, and the project root stays clean. `/regent:init` Step 0.5 (now `skills/init/settings.md`) writes it before
  the first draft and commits it with `ai/docs/` in TRACKED mode; LOCAL mode excludes it next to the SDD directory.
- Autopilot follows the project's SDD directory (`dir` in `.claude/regent.conf`, else the `sdd_dir` plugin option,
  else `ai` — `lib/regent-conf.sh`): the config is `<dir>/autopilot.conf` (still its own file), and the changes,
  specs and archive it reads and writes, the step profiles and the default `protected_paths`, `doctor`, the projects
  file of `tick --all` (each project its own), the MR and comment texts and the board's strip (`"conf"` in data.js
  outside `ai`) use it. The runner exports it as `REGENT_SDD_DIR`, so sdd-check, the sessions and their hooks agree in
  a worktree without `.claude/regent.conf`. A project without the setting is unchanged
  ([docs/autopilot.md](docs/autopilot.md#before-you-start)).

- Autopilot: one predicate, `tracker_mrs` (config.sh), says whether the tracker has merge requests — the rework, sync
  and archive candidates, `audit verify` without a checksum, the morning report's "branch pushed" line and `doctor`'s
  `REGENT_GIT_USER` check use it instead of naming Trello.

- Statusline: writes the session's `rate_limits` (5-hour and weekly use, reset times) to
  `~/.cache/regent/limits.json` for autopilot; the line itself is unchanged
  ([docs/statusline.md](docs/statusline.md#rate-limit-snapshot)).

- Lint: plans under `docs/plans/` may name files their later steps create — they skip only the missing-file
  reference check; every other check still covers them.
- Lint: the syntax pass also parses `scripts/autopilot/*.sh` and `scripts/lib/*.sh`; the Scripts-table check also
  covers `scripts/autopilot/*.sh` and `scripts/hooks/*.sh`.

### Fixed

- Evals: the commit graders of `archive/diag-ui-search`, `apply/holdout-bugfix` and `apply/holdout-fe-bugfix` missed a
  commit made through a variable (`$G commit`, the fallback to `/opt/homebrew/bin/git` when the macOS eval sandbox
  breaks `/usr/bin/git`) and scored a done commit as missing.
- Statusline docs: the plugin data directory is `regent-<marketplace>`; point `statusLine` at the copy of the enabled
  plugin (a copy left by a disabled one lacks the rate-limit snapshot) ([docs/statusline.md](docs/statusline.md)).
- Tests: every `scripts/tests/*.test.sh` unsets the caller's `REGENT_*` and `EVAL_REGENT_*` environment first
  (an exported budget made `autopilot-split.test.sh` fail); `scripts/tests/tests-env.test.sh` checks it.
- `eval-score.sh run` creates the directory of its result file (a fresh clone has no `evals/results/`).
- `autopilot.sh schedule`: systemd paths (`WorkingDirectory=`, `append:`) are written as paths, not quoted values;
  `ExecStart=` escapes `$` as `$$`; the crontab line escapes `%`; on Linux a project or log path with a newline,
  `"` or `\`, or ending in white space, is refused (exit 2).
- `sdd-check.sh diff`: after a merge of the base branch (autopilot's sync, or by hand) the base's own files and its
  removed tests no longer count as the change's — only the branch's own files, with an `INFO  base merges: <n>`
  line ([docs/sdd-check.md](docs/sdd-check.md)).
- Autopilot: `setup_cmd` and the repository's hooks in the runner's own local git calls (worktree add, the base
  merges, its commits) run without the runner's secrets (tracker, git and API tokens, the Claude login, the report
  webhook) and without its credential helper; fetch and push keep the helper. Sessions also lose
  `REGENT_REPORT_WEBHOOK` ([docs/autopilot.md](docs/autopilot.md#isolation)).
- Autopilot limits (H3): a probe whose rate-limit event says the account is blocked stops the tick at once
  (`INFO probe: rate limit <status> (<type>) — no step until <time>`) instead of starting a step that hits the
  limit; a hit weekly limit waits for the weekly reset (else 6 hours) instead of retrying every 30 minutes —
  `limits_hit_window` reads which window a session, triage or the probe hit
  ([docs/autopilot.md](docs/autopilot.md#limits)).
- `autopilot.sh status --all` without `REGENT_BUDGET_*` set no longer fails with a bash "bad substitution" (a quote
  inside `${…:-…}`).
- Autopilot: a sync redelivery of an issue in review starts its worktree from the issue's stored audit log — the MR
  no longer loses its "What autopilot ran" block, and a sync session no longer replaces the issue's whole stored log
  ([docs/autopilot.md](docs/autopilot.md#staying-current)).

## [1.6.1] - 2026-11-19

### Fixed

- Board, Specs tab: the "Pending" list showed the word "pending" instead of each requirement's name and repeated the
  same change chip on every row. A pending row now shows the REQ number, the title and the AC count from the change's
  delta spec (click to read its block); the change is named once in the heading, and a chip per row appears only when
  several changes add pending requirements to the domain. The domain bar and header no longer read as a contradiction
  ("0 requirements" next to 11 pending): "1 domain, 0 requirements, 0 AC in the main specs, 11 pending".
- Board drawer: the hash after `Commit HEAD:` in `verification.md` (top header, `## Run 1` and each
  `## Re-verify N` section) is now a link to the commit, like the task commits, when the board knows the commit
  address (`REGENT_BOARD_COMMIT_URL` or the origin remote); without one it stays text.
- `verification.md`: a re-run overwrote the top header, so round 1 lost its own date and verdict (and `ai/` is
  often gitignored, so git could not bring them back). `/regent:verify` now writes round 1 under its own
  `## Run 1 — date` section (with its `Verdict:` and `Commit HEAD:`) from the first write and never edits it; only
  the top header is overwritten. The board shows Run 1's own verdict and date; older files without the section
  keep the verdict derived from the stage table. `sdd-check` drift, archive and run counts read the top header and
  the stage tables as before.
- Board drawer: with several verification runs, Run 1 showed the verdict and date of the latest round (the top header
  of `verification.md` is overwritten by every re-run). Run 1 now takes its verdict from its own stage table (a
  failed stage means FAIL, otherwise PASS) and has no date; a single run is unchanged, and the card, archive and
  timeline still use the header.
- Board drawer: the date of a verification run showed on the left, inside the title, for a `## Re-verify N — date`
  section (and repeated "Re-verify N" next to "Run N"). Every run now shows its date next to the verdict; the
  heading label is dropped and any note after the date stays as the title. A `Date:` line still wins.
- Board usage: every run of Claude Code 2.1.323+ showed twice (a copy with $0.00 and 0 calls) — `usage.sh`
  read the `/regent:` command again from the `api-request-blob` records. It now skips them, and a turn opened by a
  background subagent's hand-back counts towards the current run (its calls, not as a prompt). The usage cache
  is parsed again from the start once.
- Board drawer: the timeline chips (All, Decisions, Tasks, Runs) and "Show N earlier entries" did nothing — the
  drawer carried `data-key` / `data-tab` itself, so every click inside it was taken for a tab switch.
- Board usage: runs showed Regent `?` when the skill path holds no version (a directory marketplace,
  `--plugin-dir`, a cache directory named after a commit). A new `SessionStart` hook, `run-version.sh`, records
  the `plugin.json` version at every startup, resume and clear in `~/.cache/regent/versions/` (every project, no
  output, records older than 30 days pruned once a day); `usage.sh` falls back to it when the path has no version.
  Sessions from before the update stay `?`; with a directory install a version change mid-session shows from the
  next startup, resume or `/clear`.

## [1.6.0] - 2026-11-18

### Added

- Board, Specs tab: **pending requirements** — the REQ numbers active changes ADD to a domain that its main spec
  does not hold yet, per domain with the changes that add them (a domain with no main spec yet gets a `new` chip);
  the `reqs` summary field now carries the domains of the deltas after a `:` (`"REQ-001":"at:auth"`, older boards
  still read). **Open in editor** links on the Specs tab: the domain's spec file and the heading line of an opened
  requirement (none in a snapshot).

- Board: **search** — the full-text search also covers the preflight lines of the active changes (labelled
  `Preflight`); a hit opens its file scrolled to the exact block that holds its line (the panel's markdown carries
  the source line of every block, `data-line`; the old approximate jump stays as the fallback); and **Also search
  the archive** — an explicit opt-in while a term is active — loads the files of the archived changes (6 at a time,
  with progress) and lists their hits in the Archive tab, opening the archived change at the line. Without the
  opt-in no archive file is loaded.

- Board: **commit links** — the hash of a task commit in the panel (Tasks list, timeline) links to the
  repository's web UI, derived from the `origin` remote (ssh, `ssh://`, `git://`, `http(s)://`; `.git` and
  credentials dropped): `github.com` → `/<owner>/<repo>/commit/<sha>`, any other host → GitLab style
  `/<group>/<repo>/-/commit/<sha>`. `REGENT_BOARD_COMMIT_URL` / plugin option `board_commit_url` (`{sha}` for the
  hash) overrides it, `none` turns it off. The remote is read on full builds only and cached in `checks/commits`;
  the snapshot export keeps the links, never credentials.

- **Plugin options for the board switches** — `board_idle`, `board_branches`, `board_overlap`, `board_editor` and
  `board_ticket_url` (`userConfig`, set when the plugin is enabled or in `/config`), with the same defaults as
  `REGENT_BOARD_IDLE`, `REGENT_BOARD_BRANCHES`, `REGENT_BOARD_OVERLAP`, `REGENT_BOARD_EDITOR` and
  `REGENT_BOARD_TICKET_URL`; the variable, when set, still wins.

- **Agent runs in `usage.md`** — `usage.sh` (both the full and the `--shared` variant) ends `usage.md` with an
  `## Agent runs` table (command, agent, runs; a `Lower bound:` line when some runs could not be counted), after
  the existing tables, which stay as they were. The board reads it, so an archived change gets its subagent budget
  in the Usage tab; a `usage.md` written before has none, as before.

- Board: **over-budget chip on the card** — a change whose subagent runs exceed the ceiling of `context/sdd.md`
  for its size shows `over budget` next to its cost; the tooltip names the command(s) over their ceiling and the
  whole cycle. From the usage records and the size the card already has (`budgetChip()`); the card and the panel
  agree.

- Board: **editor and ticket links** — every file tab of the side panel gets **Open in <editor>**
  (`REGENT_BOARD_EDITOR`: `vscode` by default, `cursor`, `idea`, `phpstorm`, `webstorm`, `none`), from the absolute
  project root now in `data.js` (`root`); a ticket key becomes a link on the card, in the panel and in the archive
  table when `REGENT_BOARD_TICKET_URL` names its address with `{id}` (environment only: no project states one in a
  form a script can read). A snapshot (`--export`) carries no root, so no editor link; tickets stay links. New
  top-level fields `root`, `editor`, `tickets` in `data.js`.

- Board: **snapshot export** — `dashboard.sh --export FILE` writes the board as one self-contained HTML file (the
  page, `data.js` and every file of `active/`, `archive/` and `specs/` inlined; no polling; every tab and panel
  works offline) to attach to an MR or send to a lead. Built in a temporary directory warmed with a copy of the
  board's caches: nothing is written to the board, the home page or the project. It holds no transcripts and no
  absolute project path (a worktree of another branch is named by its directory); usage costs are those measured
  on this machine.

- Board: **home page across projects** — every board build also keeps `index.js` (a line per board: directory,
  project, absolute path, time and signature of its `data.js`) and `index.html` in the directory above the boards
  (`~/.cache/regent/boards/`, or above `--out DIR`): the projects with their changes per column, what waits on you,
  tasks, archived changes and cost on this machine, one **Your move** across all of them, a link to each board.
  The page counts from each board's `data.js` with the board's own logic (`projectSummary()`), so the numbers match
  the boards. `index.js` is rewritten under a lock through a temporary file (boards build at the same time); a
  board whose directory is gone loses its line; a hook tick that changes nothing does not touch it. No index for a
  board inside the project (`--out .board`). Board-only: `/regent:status` stays per project.

- Board: **stale archive** — `sdd-check.sh stale` once for the whole archive: an archived change whose "Affected
  Files" a later commit changed outside the SDD cycle gets `N commits outside the cycle` under its name in the
  Archive tab, and its panel a **Changed outside the cycle** section with those commits (hash, date, subject).
  Runs on full builds only (by hand, `/regent:dashboard`, `SessionStart`), cached in `checks/stale` (key:
  `sdd-check.sh`, HEAD, every file under `ai/changes/`); the hook and `--watch` ticks keep the last answer. New
  top-level field `stale` in `data.js`. Board-only: `/regent:status --drift` reports the same lines.

- Board: **preflight on the card** — `sdd-check.sh preflight <name>` for every active change in Propose (any
  Status but `Rejected`) or Approved with no task checked off that has a delta: REQ number collisions with
  `ai/specs/`, the other active changes, the default branch and other branches' deltas, MODIFIED / REMOVED of a
  missing REQ, lost AC. Its counts join the health chip (the tooltip names both checks) and a **Preflight**
  section of the panel lists its lines. Runs on full builds only (by hand, `/regent:dashboard`, `SessionStart`),
  cached in `checks/<dir>.preflight` (key: `sdd-check.sh`, main specs, every active delta, the archived changes,
  every branch tip); the hook and `--watch` ticks show the cached answer while it still matches the files and
  never run it. New summary field `preflight`. Board-only: `/regent:status` does not show it.

- Board: **changes on other branches** — under the columns, read-only ghost cards for the active changes of every
  other local branch (read from its tip with one `git grep`, no checkout) and of every other worktree (its files on
  disk, also what is not committed there): name, branch, status and tasks; no panel, no files. A change that is
  also in this working tree, active or archived, is skipped; a change on several branches is one card. Remote
  branches are not read. Runs on full builds only (by hand, `/regent:dashboard`, `SessionStart`) and only when a
  branch tip or a worktree moved (`checks/branches`); the hook ticks keep the last answer. Off with
  `REGENT_BOARD_BRANCHES=0`. New top-level field `ghosts` in `data.js`. Board-only: `/regent:status` does not
  show it.

- Board: **Specs tab** — the main specs of `ai/specs/` per domain: the requirements with their AC (the block of
  one opens on a click), per requirement a chip for every change that added, modified or removed it in a delta or
  names it in a task (it opens that change), and the History table of the spec with the retrospective findings
  `/regent:archive` appended (`Retro:` / `FINDING:`) marked apart. The "Main specs" line of the board links to it.
  Each spec goes to `specs/<domain>.js`, loaded when its domain is shown and rewritten only when the spec changed;
  the new summary field `reqs` (both active and archived changes) comes from the parser that already reads every
  file. The requirements index is now cached in `checks/index` and runs only when a main spec changed. The page's
  Insights view moved to `templates/dashboard-insights.js` and the Specs view lives in
  `templates/dashboard-specs.js` (no change in behaviour); `dashboard.sh` copies both next to `index.html`.
  Board-only: `/regent:status` does not show it.

- Board: **Insights tab** next to Board and Archive — throughput per month by type, lead time (median, p90 by
  size and type), cost and active time per size with outliers by name, a comparison per Regent version (only
  between versions with at least 5 closed changes of a size), verification (first-pass rate, average runs to
  PASS, the stage that fails most), abandoned changes with their reason, and the cost share of propose / apply /
  verify / archive. Inline SVG, no library; built from the summaries of `data.js` only. Cost is marked as an
  estimate from this machine. New summary fields: `vruns` and `vfail` (failed stages per run) for archived
  changes too, `cmdcost` (runs and cost per command from `usage.md`) and `why` (the `ABANDONED:` reason from the
  History table of the main spec). The board also reads the legacy `Data utworzenia` as `Created`.
  Board-only: `/regent:status` does not show it.

- Board: **full-text search** — from two characters on, the search box of the header also matches the files of
  active changes (and their health lines); a card lists its first hits as `design.md:42 — …line…`, a click opens
  the panel on that file, scrolled to the hit. The files (`active/<dir>.js`) load on the first search and again
  only when their signature changes, so the 2 s poll stays one small file. Board-only: `/regent:status` does not
  search.
- Board: **subagent budget** in the Usage tab of the side panel — the subagent runs of a change per command
  against the ceiling of `context/sdd.md` for the size `tasks.md` states (S ≤ 8, M ≤ 11, L ≤ 18 for the whole
  cycle, the high end of each command's range), with a warning per command or cycle over its ceiling. A resumed
  subagent counts once per run. `usage.sh --tsv` adds the agent runs as the last column of its `M` records;
  `usage-cache/.version` makes an older cache write its sessions again (from their state, no transcript read
  twice), and a session whose transcript is gone counts as unknown (`-`), never 0. `make check` compares the
  page's ceilings with `context/sdd.md`. Board-only: `/regent:status` does not show it.
- Board: **cycle time per step** in the side panel — Propose (`Created` → the first task commit), Apply (→ the
  last task commit), Verify (→ the verification `Date`), Close (→ the archive date), in days with a bar each,
  and the whole span; the step the change is at counts until today. From the files and commits the panel
  already loads, no new `data.js` field. Board-only: `/regent:status` does not show it.
- Board: a run that is going on now shows on its card — `apply · running 3m · regent:backend-dev` (the
  command, the time since it started, the agent type of its last call) while its last call is younger than
  60 s, measured against the browser clock, so the mark goes away by itself when the builds stop; the lane
  header of that stage says `running`. `usage.sh --tsv` adds the agent type of a run's last call as the last
  column of its `R` record (older readers are unaffected; a cache of an older version gives an empty value).
- Board: `idle N days` on a card from the last commit of the change, a muted warning from 7 days on
  (`REGENT_BOARD_IDLE=<days>` changes it, `0` turns it off, passed to the page in `data.js`), and **sort by
  idle** per lane, remembered per browser. Board-only, like the live run: `/regent:status` does not show them.
- Board: the tab title starts with the number of changes waiting on you — `(2) Regent board · project` — and
  the tab icon (an inline SVG, no file) gets a dot.
- Board: **health on the card** — the board runs `sdd-check.sh change` for every active change and shows
  `2 errors, 13 warnings` on its card (nothing when clean); the side panel lists the lines, errors first, and
  a line that names a file opens it. A format error shows before the command that would stop on it, for no
  tokens. Cached per change in `checks/` of the board directory: the check runs again only when a file of
  the change, its tracked state, a main spec or `sdd-check.sh` changed. Board-only: `/regent:status` does
  not show it.
- `sdd-check.sh drift-key [<name>]`: prints what the answer of `drift` is computed from (the verified commit,
  the paths, the tree diff to HEAD, the modified files and their content) — the cache key of the board.
- Board: **overlap warning** — two active changes that share a path of "Affected Files" or a REQ / INV number
  of the same domain get `overlaps <other change>` on both cards; the side panel lists what they share, and
  the other change's name opens it. A bare file name in "Affected Files" also matches `*/name`. One run of the
  new `sdd-check.sh overlap` for all active changes, cached in `checks/overlap` until a `design.md` or a delta
  changes. Board-only: `/regent:status` does not show it.

### Fixed

- Board: a follow-up stub left by `/regent:hotfix` (`Status: Draft` + `Origin: hotfix`) showed as "awaits your
  approval" with `/regent:propose`; it now shows "hotfix follow-up" with `/regent:bugfix`, as `/regent:status`
  says.

### Changed

- Board and home page: **a new look, the same board** — the regent's register on ledger paper. The stages are
  bands strung on the cycle rail (numbered nodes, one line per empty stage) instead of columns, each giving its
  cards the full width; **Your move** is a docket beside them (above them in a narrow window) with **Main specs**
  under it; the summary sentence is the headline; one seal violet marks only what waits on you (the docket, a
  ribbon on the card, the stage node, the tab icon's dot), ruled blue what moves (progress, the current step, live
  runs, links, focus), stamp green / ochre / red pencil the state. A book serif for titles, the system sans for
  the work, monospace for commands, hashes and IDs; borders only, light and dark, down to 400 px. The card splits
  its meta line in two (what the change is, what to look at). Every field, link, tooltip, route and interaction is
  unchanged. The design system: [docs/dashboard-design.md](docs/dashboard-design.md).

- `sdd-check.sh stale` names the **archive directory** in its lines (`WARN  2026-11-12-login: …`, was the name
  without the date), so the board's Archive tab maps them to the exact archived change — two of one name no longer
  share their lines. A board cache from before still maps by name.

- `/regent:dashboard` names the boards home page (`index.html` next to the boards) and
  `dashboard.sh --export <file>`.

- **Lint: an unreleased version on a branch warns** — `framework-lint.sh` section 9 reports
  `v<version> is already released` as a WARN (not an ERROR) when HEAD is not on `master` and CHANGELOG.md has
  entries under `## [Unreleased]`, so `make check` goes on to `claude plugin validate` while work is in progress;
  on `master`, with no unreleased entry, or in CI (`CI` set — GitLab CI and GitHub Actions set it and check out a
  detached HEAD) it stays an ERROR, so MR and `master` pipelines still fail before the bump.

- Board: **overlap lists out of `data.js`** — the summary keeps per other change its name and count
  (`[["sso",3]]`), the shared items move to `active/<dir>.js` (the panel; the card's tooltip once that file is
  loaded, else "3 shared items"): `data.js` of a project with 23 active changes went from 33.9 KB to 25.8 KB.
  `REGENT_BOARD_OVERLAP=0` turns the collector off (no `sdd-check.sh overlap`, the cache removed).
- Board: **legacy dates** — a proposal without `Created` (or the legacy `Data utworzenia`) gives its first `Date`
  or Polish `Data` row as Created when it holds a date, and a verification header without `Date:` its legacy
  `Data:` — in both parsers (`CHANGE_AWK`, `model()`), so cycle time, the timeline, lead time and the archive's
  "Took" fill for older projects (on one such project 22 of 23 active changes have a Created date, was 14; 15 a
  verification date, was 3). Removed with the other legacy readers (`docs/roadmap.md`).
- Board: **a muted health chip for a draft** — a change with no proposal yet or in `Status: Draft` (also a
  `/regent:hotfix` stub) shows `draft: N to fill` in grey instead of red errors: the missing files and template
  placeholders of an unfinished draft are expected. A preflight error keeps the red chip; the full chip returns
  once the change leaves the draft. The panel lists the same lines with a note. `sdd-check.sh` is unchanged.
- Board: **idle from the last activity** — `idle N days` on a card, its tooltip, the panel and **sort by idle**
  count from the newest of the last commit of the change, the modification time of its newest file and the end
  of its last run, so a project whose `ai/` is not committed shows idle days too. New summary field `touched`
  (the newest file, epoch seconds) from the file list the build already checksums: one `stat` call per build,
  none per change. The threshold stays `REGENT_BOARD_IDLE` (default 7 days, every stage).
- Board: run times in the browser's time zone instead of UTC (the Usage tab and the timeline); `usage.md`
  keeps UTC, the panel converts it.
- Board: the drift of a verified change is cached per change (`checks/<dir>.drift`) and `sdd-check.sh drift`
  runs again only when the files of the change, HEAD or a tracked file under its "Affected Files" changed —
  with the answers of a build without the cache. On the largest local board (23 active changes, 12 verified)
  a build with nothing changed took 0.4 s instead of 14 s. A change without "Affected Files" is compared over
  the whole repo, so a commit or an edit anywhere still runs its drift.
- `sdd-check.sh drift` compares all files changed since verification in two git processes (`cat-file
  --batch-check`, `hash-object --stdin-paths`) instead of two per file, with the same lines as before: 0.3 s
  instead of 8 s for a change with 490 changed files. The board asks for the scoped drift keys of all changes
  that need one up to 8 at a time. A hook build after a commit or an edit of a source file, on the largest
  local board (15 verified changes, two compared over the whole repo): 1.4 s instead of 11.7 s.
- Board: `data.js` no longer carries the files of active changes. It holds one summary per change — active
  ones like archived ones, from one awk parser in `dashboard.sh` — and the files of an active change go to
  `active/<dir>.js`, loaded when its panel opens and again when the file changed (`data.js` names its
  checksum). A build rewrites only the files that changed and removes those of changes that are gone. The page
  polls kilobytes every 2 s instead of every artifact of every active change: on the largest local board
  (23 active changes) `data.js` went from 636 KB to 20 KB; cards, panels and the archive render the same HTML
  as before. An existing board is converted by its next build, and a tab left open on it reloads itself once.
- Usage: `usage.sh` parses only what was appended to a session transcript since the last build (a byte offset
  and the parser's state per session in `usage-cache/<session>.state`), with the result of a parse from the
  start; a truncated or replaced transcript, or a subagent transcript that is gone, is parsed from the start
  again, and a half-written last line waits for the next build. With a 50 MB session a board build after one
  more turn took 0.5 s instead of 1.9 s. One parse runs at a time per cache.
- One stage table: the stages and next commands of `/regent:status` (Step 3.7), `STAGES` in
  `templates/dashboard-lib.js` and the table in [docs/dashboard.md](docs/dashboard.md#columns) are compared by
  the lint — a difference is an ERROR of `make check` naming the files and the row. The docs table now has a
  row per stage (stage, column, flag, next command).

- The board page is two files: `templates/dashboard.html` and its logic without the DOM,
  `templates/dashboard-lib.js` (parsing, the stage of a change, usage, markdown). `dashboard.sh` copies both
  next to `data.js` on every build; the board looks and behaves as before, and an existing board picks the new
  file up on its next build.
- The page's logic is tested: `scripts/tests/dashboard-lib.test.js` runs in `make check` and `make test` under
  Node 18+ — a development dependency of the gate only (no Node → a `SKIP` line); the plugin needs none.

## [1.5.0] - 2026-11-16

### Migration notes

For a project initialised before 1.5.0. `/regent:status` points here until the version is recorded.

- **Record the version.** New file `ai/regent.conf` (`key=value` lines, `#` comments) holds the project's
  settings; `/regent:init` writes it for new projects. Create it with `# Regent project settings` and
  `version=1.5.0` after going through these notes (TRACKED: commit it).
- **TRACKED or LOCAL.** Where `ai/` lives is now one test, `git check-ignore -q --no-index ai/`: not ignored =
  TRACKED, ignored = LOCAL. TRACKED: propose (after `approve`), apply (the `tasks.md` trace), verify and archive
  commit what they write, and `sdd-check change` reports an untracked artifact of an `Approved` change as an
  ERROR — commit the artifacts of changes already in progress. An `ai/` ignored by any rule (a global gitignore
  too) now means LOCAL: nothing under `ai/` is committed; to switch, `/regent:init` Step 0.5 offers `!/ai/` in
  the project `.gitignore` ([docs/troubleshooting.md](docs/troubleshooting.md)).
- **Archive before the merge.** `/regent:archive` runs on the change branch before the MR merge and stops on
  the default branch. A change merged but not archived: archive it on a branch from the default branch
  (`chore/archive-<name>`) and merge that through an MR.
- **git-guard blocks pushes to the default branch** (also a bare `git push` while on it) and force pushes
  (`--force-with-lease` / `--force-if-includes` pass on other branches). A project that pushes to its default
  branch on purpose: `protect_default_branch=off` in `ai/regent.conf` (force stays blocked).
- **`usage.md` is opt-in.** `/regent:archive` writes it only with the plugin option `usage_md` (or
  `REGENT_USAGE_MD=1`); in TRACKED mode without active time and run start times. Turn it on to keep the
  per-change report.
- **Team settings.** `templates/project-settings.json.template` now also sets `attribution` (no AI
  attribution — git-guard rejects it), asks before force pushes and `rm -rf`, and denies reading `.env` /
  `.env.*`. A project initialised earlier: merge it into `.claude/settings.json` by hand
  ([docs/install.md](docs/install.md#team-setup-per-project)).
- **`regent-sdd-check`.** `/regent:status` calls `sdd-check` through the plugin's `bin/`, which Claude Code puts
  on the Bash tool's `PATH` while the plugin is enabled. Where it is not on `PATH`, run
  `bash <plugin>/scripts/sdd-check.sh <mode>`; in a project's CI, `<plugin clone>/bin/regent-sdd-check`.
- **Optional:** `language=<code>` in `ai/regent.conf` (e.g. `pl`) for artifact prose in another language —
  existing artifacts are not translated; the plugin option `dashboard` off (or `REGENT_DASHBOARD=0`) stops the
  background board refresh.
- **Nothing to do:** the `user-story` and ADR templates are gone (your files under `ai/docs/adr/` stay, unlisted
  by `/regent:status`); `/regent:propose` Step 1b′ is now Step 1c; the board hook no longer matches `MultiEdit`;
  the status line cache moved from `$TMPDIR/claude-statusline-*` to `~/.cache/regent/statusline/` (the old
  files can be deleted).

### Added

- Artifact language: `language` in `ai/regent.conf` (a code like `pl` or `pt-BR`, `en` by default; anything
  else → `en` and a warning) sets the language of artifact prose — `ai/docs/`, proposal, specs, design, tasks,
  verification, wiki. Structural tokens (headings, REQ/AC/T ids, field names, Status and Verdict values,
  Given/When/Then) stay English because the scripts parse them ([docs/sdd-check.md](docs/sdd-check.md));
  commit messages and code comments follow the project's conventions. `/regent:init` asks once,
  `/regent:status` shows it.
- LOCAL mode for using Regent alone in a team repo: `/regent:init` asks "team" / "only me"; "only me" puts
  `/ai/` in `.git/info/exclude` and leaves no trace in the repo — no `Makefile`, no `.claude/settings.json`,
  no commit under `ai/`, commits and MR descriptions in the project's own format (attribution goes to
  `.claude/settings.local.json` on request).
- `/regent:archive` Step 5: one closing question — keep the branch local, push it and print a ready MR
  description, or discard it (after a second confirmation it prints the delete commands; it runs none).
- Plugin options (`/config`): `boards_dir`, `dashboard`, `pricing_fetch`, `usage_md`; the matching
  `REGENT_*` variable still wins when set.
- `regent-sdd-check` — `sdd-check.sh` as a command on the Bash tool's `PATH`, usable in a project's CI.
- `/regent:status` reports the project's Regent version against the plugin's (older → these notes; newer →
  update the plugin) and unaccepted `/regent:init` drafts; an interrupted init resumes or discards its
  drafts (`ai/docs/.draft`) without touching docs accepted before.
- `/regent:testing` modes `unit`, `integration`, `e2e`, `coverage`, and a commit step; `/regent:propose`
  resumes an existing draft; [docs/install.md](docs/install.md) and
  [docs/troubleshooting.md](docs/troubleshooting.md).

### Changed

- Context is injected only in SDD projects (`ai/docs/`): the session gets `role.md`, `sdd.md`, `sdd-map.md`,
  `subagent.md`; a `regent:` subagent gets `subagent.md` only; built-in and other plugins' agents get nothing.
- One commit convention: every committing skill reads `ai/docs/conventions/git-workflow.md` (format, types,
  branch, ticket key) and names the committed paths (`git commit -- <paths>`).
- `/regent:refactor` is an entry point — scope and INVARIANTS — into the normal propose → archive cycle.
- `/regent:hotfix`: max 3 files / 2 modules (above it the user decides) instead of a time limit, a branch from
  an explicit base, a follow-up stub (`Origin: hotfix`) that `/regent:bugfix` completes, and git-guard's rules
  applied by the skill itself in a repo without `ai/docs/`.
- `/regent:bugfix` and `/regent:refactor` create the branch from `origin/<default>` before writing artifacts;
  bugfix has one test author (the dev agent), validated artifacts and an approval gate.
- `/regent:apply` stops on a red baseline, on repeated failures and on a `[DB]` BLOCK (a WARN needs your
  explicit acceptance); the dev agent reports files and the test command per task, and the session re-runs
  that test before each commit.
- `/regent:verify` rejects a PASS with a blocking finding, sends subagents' open questions to the user, runs
  the suite once; which subagent verdicts block is defined once. `regent:security-auditor` covers the full
  OWASP Top 10:2025.
- `/regent:dependency-update`: an approval gate and one package (or group) at a time, kept only on a green
  `make check`. `/regent:explore` code analysis: findings only, on Sonnet. `/regent:code-review` compares
  with three dots against the default branch and includes untracked files.
- Status line: thresholds are the lower of an absolute value and a share of the window, from the tokens
  currently in the window; it adds the session's token total and the effort level.
- Smaller prompts: agent and skill text trimmed, rare procedures moved to supporting files, `SKILL.md` capped
  at 19000 B.

### Fixed

- `sdd-check`: paths with spaces; the `diff` base includes the first task's commit; the push/MR task warning no
  longer fires on prose with non-ASCII letters (a Polish word starting with "pr").
- git-guard catches more add-everything and hook-skipping variants (`git stage`, `git add *` / `..`,
  `git commit .`, `git config core.hooksPath`, git by its path or after `--no-pager`).
- `${CLAUDE_PLUGIN_ROOT}` is expanded in the injected context; board, usage, price and status line caches are
  readable only by you; prices and costs no longer depend on the locale; `session-tokens.sh` finds the
  transcript directory as `usage.sh` does.
- `/regent:wiki`: a raw source is confirmed once per run without echoing it, `core.precomposeunicode` is asked
  first, links to no page are reported, init batches run in fresh subagents.
- `/regent:logging` and its agent stop instead of guessing when `logging-patterns.md` is missing (or take a
  `LOGGER:` block).

## [1.4.5] - 2026-11-15

### Fixed

- `/regent:verify` re-run format: the `Verdict` / `Date` / `Commit HEAD` header always describes the latest round
  (`sdd-check drift`, `/regent:archive` and the dashboard read the first one), and each re-run appends a
  `## Re-verify N — date` section with the stages it repeated — no more `Verdict: FAIL` on top of a passing re-run.
- AC are plain list items (`- AC-1: …`) in the spec templates, not checkboxes nobody checks off; whether an AC is met
  lives in tasks.md and verification.md → AC coverage. Legacy `- [ ] AC-n` still parses.
- `proposal.md` decisions table: a new row goes directly under the last one (a blank line breaks the table), and
  `|` inside a cell is written as `\|`.
- `/regent:apply`: an `AMEND` goes to `proposal.md` only — never as paragraphs above the task list in tasks.md.

## [1.4.3] - 2026-11-15

### Fixed

- `/regent:apply` Step 0 resolves tasks that cannot get a commit (branch creation, push/MR, a manual smoke check —
  tasks.md written before 1.4.2) before implementation: out of tasks.md with a `DECISION`, instead of leaving them
  open with no moment to check them off.

## [1.4.2] - 2026-11-15

### Fixed

- `/regent:apply` no longer points to `/regent:verify` while tasks are open: Step 5 counts `x/y` with
  `sdd-check change` and suggests verify only at x = y, otherwise it lists the open tasks; a task that does not
  belong in apply goes through Step 4.5 with a `DECISION` instead of being skipped. `/regent:verify` Step 0 stops on
  an open task.
- `regent:spec-writer` no longer writes tasks that change no files: the branch is created by `/regent:apply` Step 2
  (proposed when on the default branch), a manual smoke check goes to design.md → Smoke (verify Stage 8).
  `/regent:propose` Step 2.5 checks it, `sdd-check change` warns about a branch-creation task.

## [1.4.1] - 2026-11-15

### Fixed

- `regent:spec-writer` no longer turns a delivery gate ("CI pipeline green") into an AC covered by a "push MR"
  task: tasks hold only `/regent:apply` work, push and the MR come after `/regent:verify`, and the gate goes to
  `proposal.md` as an `ASSUMPTION`. `/regent:propose` Step 2.5 checks it, and `sdd-check change` warns about a task
  that pushes or opens an MR/PR.

## [1.4.0] - 2026-11-12

### Added

- `/regent:dashboard` and `scripts/dashboard.sh`: an HTML kanban board of the SDD cycle — a column per stage
  (the "Where am I?" stages of `/regent:status`), a card per active change with task progress per layer,
  verification stages and the next command, a "Your move" list of what waits on you, a light/dark/auto theme
  switch, an Archive tab with closed changes as a filterable table, a side
  panel with a timeline (proposal, decisions, task commits, verification, archive) and every file of the
  change rendered. A static page from `templates/dashboard.html`, no server and no dependencies; archived
  changes load on demand, so a long history keeps the board fast ([docs/dashboard.md](docs/dashboard.md)).
- Hook `scripts/hooks/dashboard-refresh.sh`: in an SDD project (`ai/docs/`), the board rebuilds itself in the
  background when a session starts, after every turn and subagent, and at most every 20 s while tools write.
  One board path per project (`~/.cache/regent/boards/`), shared by every session of the project, one build at
  a time; nothing keeps running after the last session ends. The open page follows the work live.
- `scripts/usage.sh` and `scripts/pricing.tsv`: Claude Code usage of a change measured from the session
  transcripts — per `/regent:` command run the Regent version, active time, prompts, and per model × effort ×
  agent the calls, tokens (input, cache write, cache read, output) and an API-equivalent cost. The board shows
  it on the cards, in a Usage tab of the side panel and as columns of the Archive tab.
- `/regent:archive` writes it to `usage.md` in the change before the move (transcripts expire after ~30 days),
  and its summary gives the cost and the active time.

- Verification on the board: a card shows one square per stage with its current result (the latest run that
  checked it), labelled with the run number; the side panel lists every run of `verification.md` on its own
  row (title, verdict, date) with the stages in fixed places and the ones a re-verify skipped marked
  "Not rerun". A stage's first marker decides its colour, so "✅ 0 failing" is no longer read as a failure.

- The board's details panel is resizable: drag its left edge (or focus the edge and use the arrow keys);
  a double-click or Home restores the default width. The width is remembered per browser, like the theme.

- Markdown tables on the board: a `|` inside inline code or escaped as `\|` stays in its cell, a blank line
  inside a table (an entry appended after one) no longer cuts it in two, short cells (a date, a type) no longer
  collapse to one letter per line, and the timeline reads the legacy Polish decisions heading and entry
  types with non-ASCII letters.

- Easier reading on the board: bold text may wrap inline code, long code wraps at `/ _ - . : = ,` instead of
  inside words, table columns no longer break words mid-letter, consecutive `Field: value` lines (Verdict,
  Date, Commit HEAD) keep one line each, the Usage tab merges model rows over all runs and drops a column of
  unknown Regent versions, the Archive tab drops columns no row fills, and the timeline has chips per kind
  (decisions, tasks, runs) and shows the latest 30 entries until asked for the earlier ones.

- Prices follow Anthropic's pricing page with no user action: `scripts/pricing-fetch.sh` reads the "Model pricing"
  table of the page's markdown at most once a day (SessionStart hook, in the background, apart from the board build, 10 s timeout) into
  `~/.cache/regent/pricing.tsv`. `usage.sh` prefers it when it is at least as new as the shipped
  `scripts/pricing.tsv`, which stays the fallback (offline, blocked proxy, a page whose table no longer parses
  exactly) and keeps the price of a model the page drops. `REGENT_PRICING_FETCH=0` turns the fetch off.
  An archived `usage.md` keeps the prices of its day ([docs/dashboard.md](docs/dashboard.md#prices)).

### Changed

- `sdd-check.sh drift` finds files changed since verification without git's index refresh: `git diff <commit>`
  could rewrite `.git/index` under `index.lock`, and the board hooks run drift in the background while an agent
  commits. Same result, confirmed per file by blob hash.

## [1.3.11] - 2026-11-10

### Fixed

- Eval `apply-train-fe-two`: the `count-plural-forms` judge asked for "an element", while the spec asks
  `renderResultCount` to return the HTML string `<p role="status">…</p>` — correct code failed in about
  17 of 19 runs. The criterion now names the string.

## [1.3.10] - 2026-11-10

### Fixed

- Evals on macOS: every case tells the model to use `/opt/homebrew/bin/git` when `/usr/bin/git` fails. The
  eval's Bash sandbox blocks the Xcode shim, so 1–2 of 5 `/regent:apply` runs could not commit (tasks left
  open) and the rest spent turns finding a working git. The "apply does not close tasks" failures in the eval
  results came from this, not from the skill. Baseline caches are invalidated (new eval version).

## [1.3.9] - 2026-11-09

### Changed

- README and getting-started say that plugin updates are not automatic (auto-update is off by default for
  this marketplace) and how to turn it on or update by hand. `make plugin-status` also shows the latest
  release tag on the marketplace remote.

## [1.3.8] - 2026-11-08

### Fixed

- `/regent:wiki init` names things with the glossary term where the code uses another word (a class named
  after a bid for what the glossary calls a Proposal), and keeps `_Avoid:_` words to the "Don't say"
  section. On a real service module the index on Sonnet took the code's word in 1 of 3 runs (Opus: 0 of 4).

## [1.3.7] - 2026-11-08

### Fixed

- "Write in one turn" is `regent:architect`'s rule only (its definition and the `/regent:wiki init`
  prompt), no longer part of the subagent contract every agent gets. In the contract it disturbed the
  multi-step `/regent:propose` flow: since v1.3.6 `tasks.md` was missing or unsized in 2 of 7 runs
  (0 of 6 on v1.3.4), at no saving (propose cost +2–7%). `wiki init` keeps the gain.

## [1.3.6] - 2026-11-08

### Fixed

- Subagents that write files (`regent:architect`, `regent:spec-writer`) write them all in one turn, after
  all reading. Writing one file per turn resent the whole context each time: on a real service module
  `/regent:wiki init` cost +41% (Opus) against v1.1.0, with 3× the tokens.
## [1.3.5] - 2026-11-08

### Added

- `eval-ab.sh --private-evals DIR` — eval sets on private code, kept outside the repo and copied only into
  the temporary worktrees for one run ([docs/evals.md](docs/evals.md)). Nothing changes in projects.

## [1.3.4] - 2026-11-08

### Changed

- Every agent sets `effort` explicitly — `high` for `regent:architect`, `regent:code-reviewer` and
  `regent:security-auditor`, `medium` for the others. Without it a subagent on another model than the
  session ran at that model's default, and on the session's model at the user's `/effort`, so the same
  agent reasoned differently for every teammate. The lint requires the field.

## [1.3.3] - 2026-11-08

### Fixed

- Evals: `red-before-green` in the apply set missed every RED phase printed by the node:test spec
  reporter (`ℹ fail N`) and RED runs that fail on a module that does not exist yet — it failed 9 of 15
  runs although the traces show the failing test before the code. Nothing changes in projects.

1.3.1 and 1.3.2 were never released (no `v1.3.1`/`v1.3.2` tags): the 1.3.1 release commit stayed on the
unmerged `perf/subagent-rules` branch.

## [1.3.0] - 2026-11-06

### Changed

- `/regent:init` and `/regent:wiki init` run `regent:architect` on Sonnet by default (the call's model
  overrides the agent's Opus) — both run once per repo across many repos. `--model opus` keeps Opus
  for a repo the team marks as critical. The other `regent:architect` calls are unchanged.
## [1.2.0] - 2026-11-06

### Changed

- Artifacts are written once: `regent:spec-writer` and `regent:architect` write their files themselves
  (only the paths the prompt names, under `ai/`) and report the paths — no more full content in the
  report for the main session to write again. `/regent:propose` keeps the `Status: Draft` gate on the
  written files; in `/regent:init` and `/regent:wiki init` a rejection removes the written drafts.
  `regent:architect` gets `Write, Edit`; `/regent:explore` stays read-only because its prompt names no
  paths (a lint rule keeps it so). `/regent:revise` and `/regent:wiki ingest` keep their diff reports.
## [1.1.1] - 2026-11-06

### Added

- Skill evals in `evals/` (propose, apply, verify, wiki) on the `notes-app` test project and
  `scripts/eval-score.sh` — one result line per run (quality, cost, tokens, tokens per model, time,
  noise) and a keep/discard decision; `scripts/eval-ab.sh` runs the whole A/B of two refs in one
  command, stops on a usage limit and caches clean baselines ([docs/evals.md](docs/evals.md)).
  Not used by the plugin at runtime; nothing changes in projects.

## [1.1.0] - 2026-11-05

### Changed

- Release model: `master` is the release branch and every merge is tagged `v<version>` — the `stable`
  branch and the `#stable` source are gone. Install source, `make install` and the project template use the
  plain remote URL again. Registered with `#stable`: run `make plugin-reinstall`.
- `make release` only tags and pushes the tag.

### Added

- Lint: the plugin version must have a `CHANGELOG.md` entry and must not be already released (tagged on
  another commit) — every MR bumps the version.

## [1.0.0] - 2026-11-05

First versioned release.

### Added

- Versioning: `version` in `.claude-plugin/plugin.json`, `v<version>` tags and the `stable` release
  channel; `make bump` and `make release`.
- `/regent:init` Step 3.6 — Regent declared in the project's committed `.claude/settings.json`
  (`templates/project-settings.json.template`), so the whole team gets the harness with the repo.

### Changed

- The remote marketplace source is pinned to `#stable` (`make install`, README, project template):
  plugin updates arrive per release, not per commit on `master`.

## Earlier GitHub releases

The first GitHub releases were numbered on their own line: their tags `v1.4.0` and `v1.4.1` are not the
`[1.4.0]` and `[1.4.1]` entries above.

### GitHub v1.4.1 - 2026-11-12

The `count-plural-forms` eval fix listed under [1.3.11].

### GitHub v1.4.0 - 2026-11-11

#### Added

- Public release on GitHub under the Apache License 2.0 (`LICENSE`, `NOTICE` with the author attribution,
  `license`/`homepage`/`repository` in the manifest).
- README: badges, an Author and a License section; `CITATION.cff` for GitHub's "Cite this repository".

#### Changed

- The marketplace source is `https://github.com/DanielDrzazga/regent.git` (`make install`, README,
  getting-started, the project settings template).
- `main` is the release branch: `make release` runs on `main` and compares with `<remote>/main`; the repo
  rules, CONTRIBUTING, README and evals docs say `main` and PR instead of `master` and MR.

#### Removed

- The internal token optimization plan (`docs/plans/`).
