# Autopilot — Regent working unattended from a task board

Autopilot takes an opted-in issue from a tracker (GitHub, GitLab, Trello, Jira), runs the SDD cycle on it without a
person in the session — `/regent:propose`, `/regent:apply`, `/regent:verify` — and hands back a merge request. It
works only on issues a person labeled, written by an author you allowed, inside a time window and a usage budget
you set.

What it does **not** do: it never merges, never pushes to the base branch, never force-pushes, and runs
`/regent:archive` only when you ask for it (`archive = mr` or `in-mr`, [archive](#archive); default `off`: a person's
step). The human gate moves from "approve the proposal in
the session" to "review the MR" — with `autonomy = spec` also "accept the Draft proposal" — it does not disappear.
The design and the build order are in [plans/autopilot.md](plans/autopilot.md).

New here? Start with the [quick start for GitLab](#quick-start-gitlab) — one page, GitHub included. The rest of this page is
the reference.

## Quick start (GitLab)

From an SDD project to a first shadow night. You need a project with `ai/docs/` (`/regent:init`) whose `origin` is the
GitLab project, `jq`, `curl` and a logged-in `claude` on the machine, and on Linux also `bwrap` (bubblewrap) and `socat`.
On GitHub follow the same steps with [these differences](#the-same-on-github).

1. **The bot's token.** In the GitLab project: *Settings → Access tokens*, role **Developer**, scopes `api` and
   `write_repository`. GitLab makes a bot user for it. No project access tokens on your plan → a separate GitLab user with
   the Developer role and a personal access token with the same scopes. Do not use your own token: its user may not be in
   `allowed_authors`.
2. **The base branch.** *Settings → Repository → Protected branches*: "Allowed to push and merge" for the default branch is
   **Maintainers** or **No one**, so the server refuses a push from the bot.
3. **The secrets file**, outside the repo. Write the token into both lines with an editor:

   ```bash
   mkdir -p ~/.config/regent && touch ~/.config/regent/autopilot.env && chmod 600 ~/.config/regent/autopilot.env
   ```

   ```ini
   REGENT_TRACKER_TOKEN=<the bot's token>
   REGENT_GIT_TOKEN=<the bot's token>
   ```

   A machine nobody logs into also needs `CLAUDE_CODE_OAUTH_TOKEN=<what claude setup-token prints>`.
4. **The config**, `ai/autopilot.conf`. Change the first three values, then commit the file; every key left out has its
   [default](#config--aiautopilotconf):

   ```ini
   tracker.host = gitlab.example.com
   tracker.project = group/app
   allowed_authors = alice            # GitLab user names whose issues may run, comma-separated
   tracker = gitlab
   enabled = true
   mode = shadow                      # only logs what it would do; live = works
   autonomy = spec                    # stops at a Draft proposal for you to accept
   schedule.window = 22:00-07:00
   budget.five_hour_usd = 15
   budget.weekly_usd = 150
   ```

   `origin` is an ssh URL → add `git.push_url = https://gitlab.example.com/group/app.git`, because the token works over https
   only.
5. **Check it** in the project root. Every `ERROR` line must be gone; a `WARN` may stay:

   ```bash
   REGENT=$(jq -r '.plugins["regent@regent"][0].installPath' ~/.claude/plugins/installed_plugins.json)
   bash "$REGENT/scripts/autopilot.sh" doctor
   ```
6. **A first issue.** Create the labels `regent` and `regent-approved` in the project. Set `regent` on a small issue written by someone in
   `allowed_authors`. `bash "$REGENT/scripts/autopilot.sh" status --tracker` now lists it as runnable.
7. **A shadow night.** Install the schedule, and in the morning read what autopilot would have done and at what estimated
   cost:

   ```bash
   bash "$REGENT/scripts/autopilot.sh" schedule install
   bash "$REGENT/scripts/autopilot.sh" shadow-report
   ```
8. **Live.** Set `mode = live` and commit. The next night opens a draft MR with the proposal; add the label
   `regent-approved` to the issue to accept it, and the following ticks build it up to an MR for your review.

A plugin update moves the plugin: set `REGENT` and run `schedule install` again. To hold one issue back, set `regent-skip` on
it; to stop everything, `bash "$REGENT/scripts/autopilot.sh" stop`.

### The same on GitHub

- Token: a fine-grained personal access token of a separate user with write access to this one repository, with Issues, Pull
  requests and Contents read and write.
- Base branch: a ruleset with "Require a pull request before merging", with the bot not on the bypass list.
- Config: `tracker = github`, `tracker.project = owner/repo`, no `tracker.host`; `allowed_authors` holds GitHub logins.

## How it works

```
launchd / systemd timer / cron, every 15 min         (autopilot.sh schedule install)
        │
        ▼
autopilot.sh tick ──► gate: config valid? enabled? regent-stop? lock? /regent commands;
        │                   kill switch? window?                                      exit 2 / 11
        │             limits: limit-until → rate-limit snapshot → USD ledger           exit 12
        │             queue: opted-in issues of allowed authors; choice of ONE step   exit 10
        ▼
git worktree  ~/.cache/regent/autopilot/<project>-<checksum>/wt/<change>   (branch regent/<key>-<slug>)
        │
        ▼
claude -p "/regent:<step> <change> …"   REGENT_AUTOPILOT=1 · no tracker token · no push · isolated settings
        │   the SessionStart hook injects context/autopilot.md + autopilot-steps.md + autopilot-verify.md (the unattended rules)
        ▼
the runner judges the result on disk ──► comment · push · draft MR / MR · labels · or park for a person
```

- A **tick** does at most one cycle step of one issue in a fresh `claude -p` session, then exits. The OS scheduler
  starts the next one. Nothing runs between ticks, so a crash or a limit stop loses one step at most.
- The **state lives where it already lives**: the tracker's labels, the change's branch, `ai/changes/<change>/` on
  that branch. There is no state file to reconcile — you can stop the runner, move it to another machine or run a
  tick by hand.
- Work happens in a **git worktree outside your checkout**: your working tree and your own sessions stay untouched.
- The model does only the SDD cycle. Choosing the issue, the clock, the limits, the tracker, the push and the MR are
  a bash script (`scripts/autopilot.sh`): deterministic, and it costs no tokens. The `claude` process gets neither
  the tracker token nor push rights.

The project's board (`/regent:dashboard`) shows what autopilot does on one strip: its state, the ledger against both
budgets, the snapshot, the last ticks, the shadow plan, and a tag on the cards it works on — read offline from the
files below ([dashboard.md › Autopilot](dashboard.md#autopilot)).

One issue goes `propose` → (`autonomy = spec`: a draft MR with the proposal, a person accepts it) → `apply`, one
or more sessions → `verify` → `deliver` (the MR). Review comments and a failed pipeline on that MR can bring it back
for a [rework round](#review-and-ci-feedback). Anything the model must not decide alone parks the issue with a
question for a person.

## Before you start

| Need | Why |
| --- | --- |
| `bash` 3.2+, `git`, `jq`, `curl`, `claude` on `PATH` | the runner; no `gh`, no `glab`, no Python |
| an SDD project (`ai/docs/`, from `/regent:init`) with an `origin` remote | autopilot runs the SDD skills; it branches from and pushes to the remote |
| a Claude subscription login on the machine | the runner removes `ANTHROPIC_API_KEY` from every session; the limits are read from the subscription's rate-limit events (an API key is [not supported](#limits-of-the-feature)) |
| a machine that is awake during the window | a Mac on power with `caffeinate -s`, or a server ([the window and "24 h"](#the-window-and-24-h)) |
| Linux/WSL2: `bwrap` (bubblewrap) and `socat` | Claude Code's Bash sandbox ([isolation](#isolation)); native Windows has no sandbox — use WSL2 |
| a tracker account for the bot | its token, kept from pushing to the base branch by the server ([bot account](#bot-account)) |

**`ai/` on this page is the project's SDD directory**: `dir` in `.claude/regent.conf`, else the `sdd_dir` plugin
option, else `ai` — resolved as every Regent script does (`scripts/lib/regent-conf.sh`, [context/sdd.md](../context/sdd.md)).
With `dir = docs/sdd` the config is `docs/sdd/autopilot.conf` (a file of its own, not keys of `.claude/regent.conf`),
the changes are under `docs/sdd/changes/`, and the default `protected_paths`, the step profiles, `doctor`, the
tracker texts and the board's strip follow. `autopilot.sh` resolves it once and exports it as `REGENT_SDD_DIR`, so the
adapters, `sdd-check`, the sessions and their hooks use the same directory in a worktree that has no
`.claude/regent.conf` (LOCAL mode); `tick --all` lets each project resolve its own. Without a setting it is `ai/`.

## Setup

The full version of the [quick start](#quick-start-gitlab), for every tracker. In this order; the commands run in the project root. `${CLAUDE_PLUGIN_ROOT}` is the plugin's directory
(`~/.claude/plugins/cache/regent/regent/<version>/` for an install from the marketplace).

1. **The bot account and its token.** Create the tracker token as [Bot account](#bot-account) describes and
   protect the base branch on the server.
2. **The config.** Copy the template and edit it — it holds no secrets, commit it:

   ```bash
   cp ${CLAUDE_PLUGIN_ROOT}/templates/autopilot.conf.template ai/autopilot.conf
   ```

   Set at least `tracker`, `tracker.host` (GitLab, Jira), `tracker.project`, `allowed_authors` (the logins whose
   issues may run — on Jira Cloud accountIds: a user's profile URL ends in `/jira/people/<accountId>`; on Jira Data
   Center user names), the window and the budgets. Jira also takes `jira.api` (`cloud` or `dc`) and
   `jira.issue_type` ([Tracker API calls](#tracker-api-calls)). Leave `enabled = false` for now. Every key:
   [Config](#config--aiautopilotconf).
3. **The secrets file** — `~/.config/regent/autopilot.env`, mode 600, never in a repo:

   ```bash
   mkdir -p ~/.config/regent && touch ~/.config/regent/autopilot.env && chmod 600 ~/.config/regent/autopilot.env
   ```

   Lines `NAME=value` (`export ` and quotes are allowed): `REGENT_TRACKER_TOKEN` (the bot's token),
   `REGENT_TRELLO_KEY` (Trello only), `REGENT_JIRA_EMAIL` (Jira Cloud only: the Atlassian account that owns the API
   token in `REGENT_TRACKER_TOKEN`), `CLAUDE_CODE_OAUTH_TOKEN` (a headless machine only, next step),
   `REGENT_REPORT_WEBHOOK` (`report = webhook` only — the [morning report](#the-morning-report)),
   `REGENT_GIT_TOKEN` / `REGENT_GIT_USER` (the pushes' credential — [bot account](#bot-account)). The file is
   read, never executed; a variable already set in the environment wins over the file. `REGENT_AUTOPILOT_ENV`
   points to another file. A machine that runs several projects can give each one its own file next to it
   ([several projects](#several-projects-on-one-machine)).
4. **Claude login for a machine nobody logs into** (a server, a separate OS user): run `claude setup-token` once,
   as that user, and put the token it prints into the secrets file as `CLAUDE_CODE_OAUTH_TOKEN=…`. On your own Mac,
   logged in with `claude`, this step is optional; set the token anyway if scheduled ticks fail to authenticate.
5. **`doctor`** — every `ERROR` line must be gone:

   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot.sh doctor
   ```

   It checks the config, the tools and the Claude Code version, the secrets file mode, the tracker settings and
   token (it must `list` this project's issues), the bot account and the server-side protection of the base branch,
   the sandbox ([Commands](#commands)), and two things that otherwise park every step: the autopilot home under a
   `.claude/` directory (Claude Code denies every write there — set `REGENT_AUTOPILOT_HOME` elsewhere) and a git
   exclude that ignores `ai/` (a global excludes file counts — the skills could not commit a new artifact), and
   two `WARN`s: `allowed_tools` without `Bash(mkdir:*)` while `archive` is on, and an installed [schedule job](#scheduling)
   (launchd plist or systemd unit, of the project or of `schedule install --all`) that runs another `autopilot.sh` than
   the one running `doctor` — a plugin update moves the plugin, so `schedule install` again.
6. **The labels.** Create the opt-in label (`regent`, or what `label` says) on the tracker — a person sets it. The
   runner creates its own `regent-*` labels the first time it needs one; create `regent-approved` yourself if
   people should find it in the label picker before that ([Labels](#labels-and-what-a-person-does)).
7. **A shadow week.** Set `enabled = true` and `mode = shadow`, install the schedule (next step), label a few real
   issues and read `autopilot.sh shadow-report` each morning: it shows what autopilot would have done, at what
   estimated cost, and where the budgets would have stopped it — while writing nothing to the tracker or git
   ([Trying it without risk](#trying-it-without-risk)). Adjust the budgets and the window, then
   `autopilot.sh shadow-reset`.
8. **The schedule:**

   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot.sh schedule print     # see what would be installed
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot.sh schedule install   # macOS: launchd · Linux: systemd timer
   ```

   The job runs `tick` every 15 minutes; the tick's own gate decides whether it works ([Scheduling](#scheduling)).
   Without launchd and systemd (a container): `autopilot.sh schedule loop`, started detached.
9. **Live.** Set `mode = live` with `autonomy = spec`: every proposal waits in a draft MR for a person. Move a
   project to `autonomy = mr` once its proposals prove good — `doctor` then demands the server-side protection
   (an ERROR instead of a WARN).

To stop everything at once: `autopilot.sh stop` (the kill switch); `autopilot.sh resume` lifts it. Away from the
machine: the `regent-stop` label or a `/regent stop` comment ([from the tracker](#controlling-autopilot-from-the-tracker)).

## Labels and what a person does

One label model for all four trackers (Trello: board labels; Jira: issue labels, which have no spaces — `doctor`
refuses a space in `label` on Jira). The change type and the priority also read the tracker's own fields: `type.<type>`
and `priority` match a label or a native value — Jira's issue type and priority, GitHub's issue type, GitLab's
`issue_type` ([type and priority](#type-and-priority)). The labels are the runner's state on every tracker; the `status.*`
keys also move the task for people — the card to a list, the issue to a status, to a board column label or (GitHub,
with `github.project`) to an option of a project's Status field — by default to one named like `In Progress`, `Doing`,
`Review` or `Blocked` when the board, workflow or project has one ([Task status](#task-status)).
A person sets the opt-in label (`label`, default
`regent`), `regent-approved` and the other labels marked *person* below; the runner sets and removes the rest. The runner's label names are fixed — `label`
renames only the opt-in.

| Label                | Meaning                                                | Set by | What a person does                                                                                                                   |
| -------------------- | ------------------------------------------------------ | ------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| `regent`             | opted in, in the queue                                 | person | sets it on an issue written by an allowed author; it stays as the opt-in marker                                                     |
| `regent-working`     | claimed; a comment names the host and the branch       | runner | nothing — the runner removes it                                                                                                      |
| `regent-needs-human` | parked; the comment holds the questions or the error   | runner | answers in a comment (or fixes the branch), then **removes the label** → back to the queue (one comment does both: [`/regent accept`, or any answer with `resume = reply`](#answering-a-question)); comments after the question go to the next step as answers; uncommitted files the session left are set aside on the host first ([steps](#steps)) |
| `regent-why:<category>` | why the issue carries `regent-needs-human`: `question` (an answer is needed), `tools` (denied tools: widen `allowed_tools`), `rule` (a [park rule](#park-rules): scope or dependencies), `rework` (`rework.max_rounds` reached), `split` (a [split proposal](#large-issues) waits) | runner | reads it in the issue list — the list shows labels, not comments — and opens the issue for the to-do; it is removed with `regent-needs-human` (by the runner, or at the next tick when a person removed that one) |
| `regent-spec-review` | `autonomy = spec`: the Draft proposal is in a draft MR | runner | reviews `ai/changes/<change>/` in the draft MR and adds `regent-approved` to accept it; to reject it, removes the opt-in label and closes the draft MR (there is no revise round yet) |
| `regent-approved`    | the person accepted the proposal (or a `[DB]` task)    | person | sets it to accept; the runner removes it at the `approve` step                                                                      |
| `regent-spec`        | this issue stops at the Draft proposal ([per issue](#per-issue)) | person | sets it to see the spec first even when `autonomy = mr`; beside `regent-auto` it wins                                     |
| `regent-auto`        | this issue may run to the MR — only when `autonomy = mr` ([per issue](#per-issue)) | person | marks an issue meant for the whole cycle; it never raises `autonomy = spec`                                             |
| `regent-review`      | the MR is open; autopilot is done                      | runner | reviews and merges the MR (with `archive = off`, then runs `/regent:archive` on a branch from the base; `mr` and `in-mr`: [archive](#archive)); review comments to fix → `regent-rework` |
| `regent-rework`      | take the MR's review comments and failed pipeline into a fix round ([review and CI feedback](#review-and-ci-feedback)) | person (`rework = label`) | sets it beside `regent-review` after commenting on the MR; the runner removes it when the round is delivered |
| `regent-failed`      | circuit breaker: `budget.per_task_usd` reached, or a session left uncommitted changes | runner | reads the comment (the spend and the reason); removes the label to try again — uncommitted files are set aside first ([steps](#steps)) |
| `regent-skip`        | kept out of the queue, whatever its other labels say ([taking one issue out](#taking-one-issue-out)) | person | sets it to hold an issue back without touching the opt-in label; removes it → back in the queue at the next tick |
| `regent-stop`        | remote kill switch, on any open issue                  | person | sets it to stop autopilot on every host that watches the project; removes it and runs `autopilot.sh resume` to start again ([from the tracker](#controlling-autopilot-from-the-tracker)) |
| `regent-epic`        | split into child issues ([large issues](#large-issues)); not runnable | runner | nothing — the children carry the work; removing the label (and the opt-in) is up to the person when they are done |
| `regent-chore`       | the issue of an [idle chore](#idle-chores) (`stale`); never opted in | runner | reads the list, fixes the specs or opens follow-up changes, closes the issue |
| `size:S` / `size:M` / `size:L` | the issue's size — the estimate's size before `tasks.md` exists; marks it triaged | runner ([triage](#triage)) or person | sets it to skip the triage of an issue whose size is known |

An issue is **runnable** when it has the opt-in label, an author in `allowed_authors`, and none of `regent-skip`,
`regent-needs-human`, `regent-review`, `regent-failed`, `regent-spec-review` without `regent-approved`, and every issue
its `Blocked by:` lines name is closed ([dependencies between issues](#dependencies-between-issues)) — an issue in
`regent-review` comes back only for a [rework round](#review-and-ci-feedback). Removing the
opt-in label takes an issue out of the queue at the next tick (work in flight stays on its branch).

### Taking one issue out

`regent-skip` keeps one issue out of the queue on every tracker, while the opt-in label and the rest stay as they are.
Each tick that reads the queue prints `SKIP <key> regent-skip (kept out of the queue by a person)`, and
`autopilot.sh status --tracker` prints the same line, so a forgotten label is seen. Only a person sets or removes it: no
step and no `/regent` command does.

- **An issue not started** does not start: no claim, no triage, no comment.
- **An issue in progress** takes no next step. A session that runs when the label is set finishes, and its result is
  handled as always (a commit, a push, a label). The worktree, the branch and the labels stay, so the work goes on from the
  same step when the label is gone. To stop the running session too, use the [kill switch](#controlling-autopilot-from-the-tracker).
- **An issue in `regent-review`** gets no rework round and no merge of the base; its MR stays open and a person can merge it.
- **Issues it blocks** (`Blocked by:`) keep waiting, as it is still open.
- A parked issue with the label is still listed under [what waits for you](#what-waits-for-you). A skipped issue does not
  count as new work.

### What waits for you

A parked issue says why in three places. The label `regent-why:<category>` (the table above; one per park, GitHub, GitLab,
Trello and Jira alike — the `label` call creates it like the other labels) is what the tracker's issue list shows. The
park comment starts with one headline line, `**Regent autopilot needs you** — <the reason in one line>. **To do:** <what
to do>.`, then a blank line and the text it always had (`Regent autopilot: needs a person (…)`, the report, the last
Bash commands). And `<project>-<checksum>/human.tsv` — what the [board](dashboard.md#autopilot) and a status read
without asking the tracker. A tick rewrites it (a temporary file in the same directory, then `mv`; never in shadow mode,
`select --print`, the morning report or a hook): at each park, from the list it reads for the queue (also before it ends
outside its window), and at its end.

```
#regent-human<TAB>1<TAB><at><TAB><qat><TAB><idle>
<kind><TAB><key><TAB><step><TAB><since><TAB><reason><TAB><to-do><TAB><url><TAB><title>
```

`at` is the write, `qat` the last queue a tick read, `idle` is 1 when that tick found nothing else to run (exit 10,
nothing picked; 0 after a step, a park or the limits, unchanged after exit 2 and 11). A row per issue, one line each
(no tab or newline, at most 160 bytes, `-` for empty), `kind` one of: `needs-human`, `failed`, `approve` (a Draft
waiting for `regent-approved`) and `blocked-unknown` (a `Blocked by` line that names no issue, itself or a cycle) —
these wait for a person and are counted — and `blocked` (it waits for another issue) and `review` (an MR is open),
which do not; the same for `archive-review`, the open archive MR (`archive = mr`: the runner knows its url from opening it; the row goes when a tick sees the change gone from `<SDD directory>/changes/` on the base or the `-archive` branch gone from `origin`, as far as the last fetch says — no tracker call). A parked change in `archive.parked` is a row of kind `archive` unless its issue has one. A row the file
did not know (parked on another host, or by a person) takes its reason from the local report, else `-`
("see the issue"), and no [notification](#notifications); a row whose label is gone is dropped. `url` is only ever an `https` link.

`regent-why:<category>` follows the park: a second park in another category replaces the label (one call); when a
person removes `regent-needs-human`, the next tick removes the stale category label (one call, only then); `/regent
accept`, `/regent retry`, `/regent abandon`, an answer with `resume = reply` and a split remove it with the other labels.

More about the rows:

- `approve` is written the moment the runner opens the Draft MR (`autonomy = spec`), so the board shows it at once and
  it [notifies](#notifications) like any park.
- `archive-conflict` (counted) replaces an `archive-review` row when the open archive MR no longer merges into the base
  — typically two archive MRs of one new domain, whose second adds `<SDD>/specs/<domain>.md` again (add/add). A tick
  checks it from the refs of the last fetch with `git merge-tree --write-tree` (git 2.38 or newer; an older git cannot
  say, the row stays `archive-review`). The to-do: merge `origin/<base>` into the archive branch and push (keep both
  blocks), or close the MR; once it merges clean the row turns back. No notification: it is not a park of the runner.
- The fetch behind all of this is `git fetch --prune origin` (once per tick, the archive check once per hour), so an
  archive branch deleted on the remote — a closed MR — leaves the board within the hour.
- A line of `archive.parked` goes when its change is gone from `<SDD directory>/changes/` on the base (a person
  archived it by hand); the check uses the refs of the last fetch, in a live tick only.
- When the hourly check first queues a merged change, the runner takes `regent-review` off its (closed) issue — GitHub
  and GitLab, where the issue key starts the change name — best effort, one call.
- A tick that ends outside `schedule.window` refreshes the rows from the list the gate read; an opted-in issue with
  no Regent label that no row knows ends the `idle` state (the next window has work).

### Type and priority

The change type ([per issue](#per-issue)) and the queue's priority ([tick](#tick)) are not the runner's state, so they
are not in the table: `type.bugfix` (default `bug`), `type.feature` (default empty), `type.refactor` (default
`refactor`) and `priority` (default `priority:high,priority:medium,priority:low`, highest first) each hold candidates
— a comma list, each a label name or a **native value** of the tracker, compared case-insensitively with the
surrounding spaces trimmed (as the [status keys](#task-status)); empty or `off` names none. An issue matches a
candidate when one of its labels or one of its native values equals it. A native value feeds only these keys: it never
counts as one of the runner's labels (an issue type named `regent-failed` parks nothing), the runner never adds or
removes one, and a split child does not inherit it.

| Tracker | Native values (the `list` verb's last column)                                    | Example                                                                 |
| ------- | -------------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| Jira    | the issue type's name and the priority's name (`issuetype`, `priority`)          | `type.bugfix = bug` matches a label `bug` **and** an issue of type Bug; `priority = Highest,High,Medium,Low,Lowest` ranks by the Jira priority |
| GitHub  | the issue type's name (`type.name` — an organization's issue types; empty where it has none) | `type.bugfix = bug` matches the organization's Bug type                 |
| GitLab  | `issue_type` (`issue`, `incident`, `task`, `test_case`)                          | `type.bugfix = bug,incident` — an incident is a bugfix too              |
| Trello  | none — labels only                                                               | `type.bugfix = bug` matches the card label `bug`                        |

A candidate with a space (`type.feature = New Feature`) can only match a native value — a Jira label has none. Jira:

```ini
tracker = jira
type.bugfix = bug                         # the label bug or the issue type Bug
type.refactor = refactor,Tech Debt        # a label refactor or a Tech Debt issue type
priority = Highest,High,Medium,Low,Lowest # Jira's default priorities; an issue without one ranks last
```

Both Jira fields and GitHub's `type` field are written from the API reference, not read from a live host — **to verify
live** (a Jira site may hide the priority field; GitHub returns `type` only where the organization has issue types).
`doctor` names what feeds the type and the priority on the configured tracker
(`OK type/priority: labels + Jira issue type and priority (their names)`) and the effective values.

Every comment the runner writes starts with `Regent autopilot` and names the branch. Its decisions show up in two
places: the comments on the issue, and the `ASSUMPTION (autopilot)` rows of `proposal.md`, which the MR
description lists — the MR review is where a person checks every decision the model made alone.

### Task status

Every board and workflow has its own columns, so the status a task shows people comes from four keys shared by all
trackers, each with a default:

| Key              | Default                        | When                                                                    |
| ---------------- | ------------------------------ | ----------------------------------------------------------------------- |
| `status.todo`    | empty                          | where autopilot creates tasks (the morning report's, split children, the stale chore) |
| `status.working` | `Doing,In Progress`            | the runner adds `regent-working`                                        |
| `status.review`  | `Review,In Review,Code Review`  | it adds `regent-spec-review` or `regent-review`                         |
| `status.parked`  | `Blocked,On Hold`              | it adds `regent-needs-human` or `regent-failed`                         |

A value is a comma list of candidates, each an id or a name (case-insensitive, surrounding spaces trimmed; a name with
a comma: use its id). The first candidate, in the value's order (not the tracker's), that the tracker has wins; with
several runner labels added at once, the last one decides the state. None of them there → `WARN status.<state>: none
of '<value>' is <what was searched> — labels only` on the adapter's stderr and the label change still succeeds: the
`regent-*` labels stay the runner's state, the status only shows it to people. `off` (or empty): labels only, no call.
An API error of the status call → exit 1, as any API error. Shadow mode never calls `label`, so it moves nothing. The
shared part (the state from the labels, the candidates, `off`, the WARN) lives in `scripts/autopilot/tracker-lib.sh`
(`status_move`); the adapter does only its own operation:

- **Trello** — the card moves to the top of the first candidate that is an open list of the board (no call when it is
  there already); `status.todo` is the list `create` puts a card in (empty: the board's first open list; set and no
  open list matches: `create` fails with an ERROR). No "Done" list: Trello has no merge request whose merge would call
  for one.
- **Jira** — a transition: the candidates match the issue's current status (no call: it is there) and the transitions
  offered from it, by the transition's id, its name or its target status's name. `status.todo` is ignored: a new issue
  starts in its workflow's initial status, and a transition right after `create` would fight the workflow.
- **GitLab** — a board column is a label (an issue board's list of that label), so the status is a label of the
  project (group labels included): a candidate matches a label's name (case-insensitive) or its numeric id. After the
  runner's own label change the issue gets the first candidate that is a project label, and every other label it
  carries that matches any candidate of a state not `off` (`todo`, `working`, `review`, `parked` — the target state's
  other candidates too, so an issue never sits in two columns) is removed — explicitly, in the same `PUT`, because
  scoped-label exclusivity (`workflow::doing` replacing `workflow::review`) is a Premium feature. No call when the
  issue carries the target and no other status label. A status label is **never
  created**: a candidate that is not a label of the project does not match, so the defaults add no `Doing` to a
  project without one. The usual setup is a scoped label per column, e.g. `status.working = workflow::doing`,
  `status.review = workflow::review`, `status.parked = workflow::blocked`. `status.todo` joins the labels of the
  issues `create` opens (set and no project label matches: a WARN, the issue is created without it). GitLab's Premium
  work-item "Status" field is not used.
- **GitHub** — the single-select field `github.status_field` (default `Status`) of the GitHub project (Projects v2)
  `github.project` names: `orgs/<org>/<number>`, `users/<user>/<number>` or the project's URL
  (`https://github.com/orgs/<org>/projects/<number>`, a `/views/<n>` allowed). `github.project` empty (the default):
  the keys are not used on GitHub, labels only, no GraphQL call (`doctor` prints an INFO line). A candidate matches an
  option of the field by its name (case-insensitive) or its option id. The move: one GraphQL query (the project's id,
  the field's id and options, the issue's node id and its item in the project with the field's current option); the
  issue not in the project yet → `addProjectV2ItemById`; then `updateProjectV2ItemFieldValue` — at most two mutations,
  none when the item has the option already. No option matches, the project has no single-select field of that name,
  or the project is not readable (null in the answer: a wrong `github.project`, or a token without access) → the WARN,
  labels only, its reason in the text — the labels are the runner's state; `doctor` makes an unreadable project an
  ERROR. Any other GraphQL error (the issue missing) or a mutation's → exit 1. `status.todo` set: the issues `create`
  opens join the project with that option (after the issue is created: no option matches, or any failure there → a
  WARN, the issue stays created; outside the project). GitHub's default Status options are `Todo`, `In Progress` and
  `Done`: the default `status.working` matches `In Progress`; review and parked need the project's own options — add
  them in the project, e.g. `In Review` and `Blocked` (then the defaults match), or set
  `status.review = Ready for review`, `status.parked = off` to your project's names. The token needs Projects access
  ([bot account](#bot-account)). Checked live (2026-12-15, a user's project, a classic token with `repo` and
  `project`): the `field(name:)` lookup with the `ProjectV2SingleSelectField` fragment (`doctor`'s `status-check`) and
  the moves of items already in the project (`In Progress` on `regent-working`, `Blocked` on `regent-needs-human`).
  Still **to verify live**: the null project and the error message for a wrong number, and whether
  `addProjectV2ItemById` on an issue already in the project returns its existing item.

`doctor` checks the keys with one call (Trello: the board's open lists; Jira: the statuses of the project's workflows
— by id or name; the move itself still needs a transition to that status from the issue's own; GitLab: the project's
labels, every page; GitHub: the project query without an issue): `OK status.<state>: <name> (<what it was checked
against>)`, `OK status.<state>: off`, or a WARN (labels only; for `status.todo` on Trello: `create` would fail; on
GitLab: new issues are created without it; on GitHub: outside the project). On GitHub a project that is not readable
is an ERROR naming the token's permission, a project without that single-select field an ERROR naming
`github.status_field`.

## Notifications

A night's park waits until someone opens the board. `notify.command` tells you at the moment it happens: when a tick
parks an issue (`regent-needs-human` or `regent-failed`), it runs your command once. Off when the key is empty (the
default); `doctor` prints `OK notify: off (notify.command empty)`, or `OK notify: <first word> on every new park (from conf|env)` — only the
first word, a `WARN` when it is not on `PATH` or not executable; the rest of the command is never printed, and `doctor`
never runs it.

A program alone — one word with no shell syntax, `~/` for the home directory — runs as it is and gets the five
arguments; anything else is a snippet for `bash -c`, whose `$1`..`$5` are the arguments (a snippet that starts a program
passes them on with `"$@"`). The issue arrives as arguments and as environment variables, never inside the text of the
command, so a title or a reason with quotes and `$(…)` is only data:

| Argument | Variable | Content |
| -------- | -------- | ------- |
| `$1` | `REGENT_NOTIFY_KEY` | the issue key |
| `$2` | `REGENT_NOTIFY_STEP` | the step that parked (`propose`, `apply`, `verify`, `rework`, `triage`, `archive`; `-` when unknown) |
| `$3` | `REGENT_NOTIFY_OUTCOME` | `needs-human` or `failed` |
| `$4` | `REGENT_NOTIFY_REASON` | the park's first line (at most 160 bytes): the first question of the report, which can quote project data — see below |
| `$5` | `REGENT_NOTIFY_URL` | the issue's `https` link, `-` without one |
| — | `REGENT_NOTIFY_TODO` | what to do, as the park comment says |
| — | `REGENT_NOTIFY_PROJECT`, `REGENT_NOTIFY_HOST` | the project's directory name, the host of the tick |

It runs in the project root, with stdin from `/dev/null`, and without the runner's secrets (`REGENT_TRACKER_TOKEN`, the
Trello key, the Jira email, the git token, `ANTHROPIC_API_KEY`, the webhook of the report) and the Claude login — the
variables a `git commit` of the runner does not get either. Its output is discarded: nothing it prints is logged.
A tick waits for it for at most `REGENT_NOTIFY_TIMEOUT` seconds (default 30; no `timeout` command needed) and then ends it — with `setsid` on the machine, the whole process group, grandchildren included.
`ticks.log` gets one line per call, `NOTIFY <key> <kind> ok`, `NOTIFY <key> <kind> failed exit=<n>` or `NOTIFY <key>
<kind> timeout`; a failure also prints `WARN  notify.command failed for <key> (…)` — and changes nothing else: the park
stands, the tick's exit code is the same.

**Once per park.** The notification goes with a park this runner made, when the issue was not already a row of
[`human.tsv`](#what-waits-for-you): the next tick that finds it still parked is silent; when a person removes the label
and the issue parks again, it notifies again. An issue first seen in the tracker's list with the label (parked on another
host, or by a person) is not announced. Shadow mode never notifies.

**Where to set it.** `notify.command` of `ai/autopilot.conf` — that file is committed, so a command that holds a secret
(a topic URL with a token, a password) does not belong there. `REGENT_NOTIFY_COMMAND` in the env file
(`~/.config/regent/autopilot.env`, or the project's own under `autopilot.d/`) wins over the conf when it is set and is
local to the machine. A secret the notification needs goes in the same file (`NTFY_TOPIC=…`), not in the command: the env
file's names are exported to the tick, so the notification sees them (the runner's own secrets, listed above, are stripped) — and so do the step sessions, so use a topic you can rotate. A `#` after a space starts a comment in the conf: write
a command that needs one in a script.

An [ntfy](https://ntfy.sh) push to a phone, as a script `~/bin/regent-ntfy.sh` and `REGENT_NOTIFY_COMMAND=~/bin/regent-ntfy.sh` in the env file (with `NTFY_TOPIC=…` beside it):

```bash
#!/usr/bin/env bash
# $1 key · $2 step · $3 kind · $4 reason · $5 url
curl -fsS -m 10 -H "Title: Regent: $3 on $1 ($2)" -H "Click: $5" -d "$4" "https://ntfy.sh/$NTFY_TOPIC"
```

**What leaves the machine.** `$4` / `REGENT_NOTIFY_REASON` is the park's first line — the model's own question or the first
line of the report — and `REGENT_NOTIFY_TODO` names the config key or label; both can quote project data (file names,
amounts, names). They go wherever your command sends them: a public service such as ntfy.sh shows a topic to anyone who
knows its name, so choose a private target (a self-hosted server, a topic that is a long random string, your own mail) or
send only `$1` and `$5` and read the reason on the issue.

A mail through the machine's `mail` command, in the conf (no secret in it):

```ini
notify.command = printf '%s\n\n%s\n%s\n' "$4" "$REGENT_NOTIFY_TODO" "$5" | mail -s "Regent: $3 on $1 ($REGENT_NOTIFY_PROJECT)" you@example.com
```

## Controlling autopilot from the tracker

Without a shell on the machine that runs autopilot, two controls work from the tracker
(`scripts/autopilot/commands.sh`, the remote stop in `scripts/autopilot.sh`).

**Remote stop.** Put the label `regent-stop` on any open issue (it does not need the opt-in label) written by an
author in `allowed_authors`. The next tick on every host sees it before any work, writes the local kill switch file
(`STOP`, naming the issue and its author) and exits 11. A session that is running when the file appears is stopped
too: the runner looks at the kill switch every 30 seconds (`REGENT_AUTOPILOT_STOP_POLL`) while a session runs and
then kills the session's process group — outcome `stopped`: no attempt counted, no label changed, one comment
`Regent autopilot: stopped by kill switch on <host> …`; the step runs again after the resume. A killed session that left
uncommitted changes ends `needs-human` instead (the comment lists them; removing the label sets them aside,
[steps](#steps)). The label on an issue of a foreign author is ignored (`INFO regent-stop on issue <key> ignored`). To
start again: remove the label, then `autopilot.sh resume` on the machine or the comment `/regent resume` — while the
label is there, every tick sets the kill switch again.

The check is one tracker call per tick (`labeled regent-stop`), made after `enabled` and before the window, so a
stop also reaches a host outside its window. When that call fails, the tick exits 2 without doing anything else:
autopilot does not work when it cannot ask whether it should stop.

**Comment commands** (`commands = on`, the default). A comment on an issue carrying the opt-in label, by an author
in `allowed_authors`, whose **whole first line** — trimmed — is one of:

| Command | Effect |
| ------- | ------ |
| `/regent status` | a reply: the next step and why, the attempts of that step, the issue's spend, the branch, what the issue waits for (and whether the kill switch is set) |
| `/regent accept` | on an issue parked with a question: takes every recommendation, removes `regent-needs-human` and `regent-why:*` — back to the queue ([answering a question](#answering-a-question)); otherwise a reply with the reason |
| `/regent retry` | removes `regent-failed` and `regent-needs-human`, resets the attempts in the worktree — back to the queue |
| `/regent approve` | adds `regent-approved` (as a person setting the label) |
| `/regent spec` / `/regent auto` | adds `regent-spec` / `regent-auto` and removes the other — the issue's [autonomy](#per-issue): `regent-spec` lowers it to `spec`, `regent-auto` gives `mr` only when `autonomy = mr`; the next tick picks it up |
| `/regent stop` / `/regent resume` | sets / removes the kill switch of the host that reads the comment |
| `/regent approve-split` | on an issue parked with a split proposal (`regent-needs-human`, the proposal in this host's worktree): creates the child issues and makes the issue an epic ([large issues](#large-issues)); otherwise a reply saying there is nothing to split |
| `/regent abandon` | removes the worktree (the branch stays; a worktree with uncommitted changes is kept for a person) and the labels `regent-working`, `regent-needs-human`, `regent-spec-review`, `regent-approved`, `regent-review`, `regent-failed`, `regent-epic` and the opt-in label |

The runner answers every command with a comment starting ``Regent autopilot: `/regent <command>` (<author>) —``.
A comment by a foreign author, an unknown `/regent …` line, a command inside a longer first line (`/regent retry
please`) and autopilot's own comments are ignored without a reply; lines below the first one are free text. A
command comment is never taken as an answer to a `NEEDS HUMAN` question, except a valid `/regent accept`.

**Several hosts on one tracker** reply once per command. A **host-local** command acts and replies on every host
that reads it: `/regent stop` and `/regent resume` (each host's own kill switch), and `/regent retry`, `abandon`,
`approve-split` and `status` on the host that has the issue's worktree (the reply names the host). Every other
command — `accept`, `approve`, `spec`, `auto`, and `retry`, `abandon`, `approve-split`, `status` on a host without the worktree —
is **issue-level**: the host first reads the issue's comments since the command again, and when a reply starting
``Regent autopilot: `/regent <command>` `` already exists it skips the command — no label call, no reply, the cursor
moves, `INFO command /regent <command> on <key>: answered by another host`. So `/regent approve` gets one label call
and one reply; `/regent retry` on an issue with a worktree on host A, read first by host B, gets B's reply (the labels)
and A's (the attempts reset). `/regent status` on a host without the worktree adds what another host last said on the
issue: `- last tick elsewhere: on <host>: <first line of its newest runner comment> (<created>)`. Two hosts that read
the same command in the same minute can still both reply; the label effects are idempotent.

Every tick with the lock reads the commands before the kill switch, the window and the choice of work — so a
`/regent resume` works while the kill switch is set, `/regent stop` stops the same tick, and `/regent retry` lets
the same tick pick the issue. A running session holds the lock: a comment written meanwhile is read by the next
tick after it; to stop a running session use the `regent-stop` label. Each comment is taken once: the time of the
last comment taken is the cursor `~/.cache/regent/autopilot/cursor/<project>-<checksum>/<key>`; without a cursor
(a new issue, a deleted state directory) only the comments after the newest reply to a command count, so a command
already answered is not replayed. Cost: the `list` call (the choice of work reuses it when no command changed a
label) and a `comments` call only for an issue whose `updated` time changed since the last tick. An issue-level
command (below) costs one more `comments` call. With
`commands = off` nothing is read and the kill switch stops a tick before any tracker call; shadow mode reads no
commands (they write). A tracker error while reading them ends the tick with exit 2 — after the
[morning report](#the-morning-report), when one is due, so the report still comes (with its note on the failed list).

### Answering a question

A parked issue goes back to the queue when `regent-needs-human` is removed. For a **question**
(`regent-why:question`) one comment can do it:

- **`/regent accept`** (`commands = on`) takes every recommendation. The next session gets the questions with their
  `recommended:` parts in `.autopilot/answers.md`, marked as accepted. Refused with a reply, and no label changes,
  when the issue is not parked, is parked for another reason (`tools`, `rule`, `rework`, `split`), its comment asks no
  numbered question, or a question has no `recommended:` (the reply names it).
- **`resume = reply`** (default `label`): a comment by an author in `allowed_authors` after the question is the
  answer; the next tick removes the labels, posts `Regent autopilot: answer of <author> read — …` and goes on. It works
  with `commands = off` too. The first such comment counts, so put all answers in one. A `/regent` command is no
  answer, and comments of other authors neither resume the issue nor reach `answers.md`. If you set
  `regent-needs-human` again afterwards, the issue stays with you until a newer answer.

Neither settles a stop that needs more than an answer: files written outside the profile, a [park rule](#park-rules),
a [split proposal](#large-issues), denied tools or the end of the rework rounds — remove the label yourself after the
fix. A question counts only when the runner's own account or an allowed author wrote it, so on a public tracker a
stranger cannot put a text there for you to accept.

Cost of `resume = reply`: a `comments` call for an issue parked with a question, only when its `updated` time changed
(`<cursor directory>/<key>.resume`), and one `whoami` a day. It runs after the window check, so an answer given by
day waits for the window; shadow mode does nothing.

## Autonomy levels

`autonomy` (in `ai/autopilot.conf`) decides where the model may approve its own work:

| Value  | The proposal                                                                                                                                                    | Then                                                                        |
| ------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| `spec` | stays `Draft`; the runner pushes the branch, opens a draft MR `Draft: <title>` with the proposal's summary and every `ASSUMPTION (autopilot)`, labels `regent-spec-review` | a person adds `regent-approved` → the runner sets `Approved` and goes on to apply, verify, the MR |
| `mr`   | the model approves it itself only when the Challenge verdict is `ACCEPT`, `sdd-check.sh change` passes, the size is ≤ `max_size`; otherwise it stays `Draft` and the issue is parked | the whole cycle runs to the MR                                              |

Start with `spec`. In both levels a product decision, an irreversible one, or one outside the issue's text ends the
session with a `NEEDS HUMAN` report instead of a guess ([unattended rules](#unattended-rules)), and the
[park rules](#park-rules) stop a dependency change, a `[DB]` task and files outside the design whatever the model
decided. `max_size` (S, M, L) is the largest proposal autopilot finishes alone.

### Per issue

`autonomy` and `max_size` are **ceilings** for the project; an issue's labels can lower them, never raise them.

- **Autonomy** — the lower of `autonomy` and the issue's label: `regent-spec` → `spec`; `regent-auto` → `mr` only when
  `autonomy = mr` (with `autonomy = spec` it changes nothing); both labels → `spec`; no label → `autonomy`.
- **Type** — `bugfix`, `feature` or `refactor`: the first `type.<type>` (in the order of those lines in
  `ai/autopilot.conf`, then the defaults) one of whose candidates the issue matches — a label, or a native value such
  as Jira's issue type or GitLab's `issue_type` ([type and priority](#type-and-priority)); none → `feature`. A
  `type.<type>` value may list several (`bug,defect,incident`). Defaults: `bug` → bugfix, `refactor` → refactor.
- **Allowed types** — an issue whose type is not in `allowed_types` is not runnable: `SKIP <key> type-not-allowed`,
  no comment, no label.
- **Size ceiling** — `max_size.<type>` when set, else `max_size`. The session gets it as `max_size` in its
  parameters (`REGENT_AUTOPILOT_MAX_SIZE`): a larger proposal is not self-approved in `mr` and the issue is parked.
- `propose` runs with `--type bugfix` or `--type refactor` for those types (`--type` of `/regent:propose`).

`autopilot.sh status --tracker` lists each runnable issue with its type, effective autonomy and size ceiling, and the issues
held back by `regent-skip`. A careful start
— only bugs, only small ones, to the MR:

```ini
autonomy = mr
allowed_types = bugfix
max_size.bugfix = S
```

Widen it one key at a time (`allowed_types = bugfix,refactor`, `max_size.bugfix = M`) as the MRs prove good; an issue
that needs a person's look at the spec gets `regent-spec`.

## Review and CI feedback

An issue in `regent-review` comes back for a **rework round** — the review comments on its MR and a failed pipeline
turned into fixes on the same branch, the same MR updated:

| `rework` | A round starts when |
| --- | --- |
| `label` (default) | a person adds `regent-rework` to the issue (after reviewing, or when the pipeline is red) |
| `auto` | `regent-rework` is added, or the MR's pipeline failed, or the MR has an unresolved review comment of an author in `allowed_authors` newer than the last delivery (one `mr-status` call per issue in review per tick, `mr-comments` when the pipeline did not fail) |
| `off` | never |

Trello and Jira have no merge requests: no rework there. Only the comments of `allowed_authors` reach the model — the review
text is data in a prompt, like the issue — and only unresolved ones (a GitHub review thread not resolved, a GitLab
discussion note that is resolvable and not resolved) created after the last delivery (after a rework delivery: after
that round started, so a comment written during a round counts for the next one). A review comment whose first line
is a `/regent <command>` is a command's form, not a remark: it is left out (commands are read from the issue's own
comments only — [control from the tracker](#controlling-autopilot-from-the-tracker)). With **`rework.comments = all`** (GitHub; default `threads`) `mr-comments` also reads
what reviewers write outside a thread: a review's **summary** (state `CHANGES_REQUESTED` or `COMMENTED`, a non-empty
body, submitted after the last delivery) as id `review-<id>`, and the PR's **conversation** comments (created after
the last delivery; a body starting `/regent` or `Regent autopilot`, and the runner's own replies, left out) as id
`comment-<id>` — both with path `-`, filtered by `allowed_authors` like a thread. GitHub has no thread for them, so
the reply to such an id is a PR conversation comment: `> <the first line of the original, 200 characters>`, a blank
line, then the reply. An `APPROVED` review's text is not read. GitLab returns its resolvable discussions only (an
individual MR note stays out); Trello and Jira have no MRs. The reviews and conversation endpoints were written from the API
reference, not checked against a live host — to verify on the first live round with `rework.comments = all`.
A rework candidate ranks with the
work in flight, before new issues, by `priority`; its estimate is `rework` 1/1.5/2.5 USD for S/M/L until the
usage samples say otherwise.

**One round**, all through the normal [tick](#tick):

1. **Start** (the runner, no tokens): the round number from the issue's comments — `rework.max_rounds` rounds
   delivered already → `-regent-rework +regent-needs-human` and a comment, no round. Then `mr-comments` (the
   review comments, filtered as above) and, for a failed pipeline, `ci-log`. Neither → the comment
   `Regent autopilot: nothing to rework …`, `-regent-rework`, no round. Otherwise the worktree is made again from
   the branch (fast-forwarded to `origin`; a branch that diverged from it → `needs-human`); a branch that carries its
   [archive](#in-the-mr) (`archive = in-mr`, found in git whatever `archive` says now) is un-archived with a `git
   revert` commit `chore: unarchive <change>` (the reason, `rework round <N>`, in the body) — one that is not one autopilot commit, or whose
   revert may conflict with a person's later commit on the same lines of `ai/specs/`, → `needs-human` naming the
   way out; then the claim (as for a new issue), `-regent-review`, and `.autopilot/review.md` (each comment: id, author, created, `path:line`, its text),
   `.autopilot/review.ids`, `.autopilot/ci.md` (the failed jobs' names and the last 200 lines of each log) and
   `.autopilot/rework` (the round, the tasks and verdict before it). The round's `.autopilot/audit.jsonl` starts as a
   copy of the issue's stored [audit log](#audit-log), so the log of the delivery and of every round stays one file.
2. **Planning session** — the prompt `Unattended rework of <change>, round <N>: follow the Rework rule. Review
   remarks: .autopilot/review.md. CI: .autopilot/ci.md.`, no skill; the write profile `rework`
   (`ai/changes/<change>/`, [permissions](#permissions)). The Rework rule (`context/autopilot-steps.md`) has it
   accept a remark that is right against the spec and the code as a task in a new `## Fixes (round M)` group of
   tasks.md (the format of `/regent:verify`'s FAIL path), decline one that contradicts an approved AC — quoting the
   REQ/AC — and stop with `NEEDS HUMAN` for one that would change an AC; a failed job becomes a Fixes task too. The
   session commits tasks.md only and ends with a `## Replies` section: one line per comment id, `<id>: FIX T-<n>`
   or `<id>: DECLINE: <reason>`. It **advances** when every id of review.md has its line, every `FIX` names a task
   of tasks.md, and a new Fixes round holds an open task — or every reply is a `DECLINE` and the pipeline did not
   fail. The runner then writes `.autopilot/replies.md` (the model cannot write `.autopilot/`). Anything else is
   an attempt (`retry`, then `needs-human`).
3. **Fixes** — the normal steps: `apply` the open tasks; `verify` (a `PASS` older than the round's Fixes tasks is
   stale). All declined and the pipeline green: no code step, straight to the delivery.
4. **Delivery** — push, the MR description updated (its "What autopilot ran" block now counts the rounds too; the
   audit log stored again), then one reply per line of replies.md in the comment's thread
   (`mr-reply`): `Fixed in <sha> (T-<n>: <task>).` — the task's commit from its trace in tasks.md — or
   `Not changed: <reason>`; the comment `Regent autopilot: delivered on <host>, branch … — rework round <N> · <url>`,
   `-regent-working -regent-rework +regent-review`, the worktree removed. A reply that fails is retried by the next
   tick (each id is answered once).

Autopilot **never resolves a review thread** — the reviewer reads the reply and resolves it, or answers in it (in
`auto` a new comment starts the next round; in `label` add `regent-rework` again). The round count lives in the
delivery comments (a worktree does not survive the delivery). A `NEEDS HUMAN` of the planning session parks the
issue as usual; [answer it](#answering-a-question), and the round is planned again with the answers.
After `rework.max_rounds` (default 3) the review goes on with a person — raise the key for more. The kill switch (or
`regent-stop`) ends a rework session like any other (`stopped`, no attempt): the issue stays `regent-working` and the
round is planned again after `resume`. `/regent abandon` also removes `regent-rework`; `/regent status` names a
pending rework round.

## Staying current

A branch that waits — in flight for days, or in review — falls behind the base branch. With `sync_base = merge`
(default) the runner merges the base into it; a merge, never a rebase (autopilot never force-pushes). Every step of
`scripts/autopilot/step.sh` (`sync_base`) first:

1. aborts a merge a killed session left in progress (its resolution was never committed);
2. `git fetch origin`; a branch a person pushed to since (in-flight work after a park, say) is fast-forwarded to
   `origin`'s — one that diverged from it is `needs-human` ("merge them on the branch first");
3. `origin/<base>` already in the branch → nothing to do (`current`; a branch that carries its [archive](#in-the-mr)
   stays archived). Else, with the change archived on the branch (`archive = in-mr`), the archive is reverted first
   (`chore: unarchive <change>`, a `git revert` commit; the body says `Unarchived for the merge of <base>.`) so the merge, the preflight and the
   drift check see the change; a revert that cannot be made → `needs-human`. Then `git merge origin/<base>` with the repo's
   own hooks (no `--no-verify`) and the commit `chore: merge <base> into <branch>` (a branch without commits of its
   own fast-forwards);
4. after a clean merge, `sdd-check.sh preflight <change>`: an ADDED REQ whose number the base took meanwhile (its
   specs, another active change, the base branch's specs) is renumbered with `sdd-check.sh renumber` and committed
   (`chore: renumber REQ-001 -> REQ-004 in <change> after merging the base`); another preflight ERROR — the base
   changed a spec this change builds on — is `needs-human` with the errors;
5. a `PASS` whose change files the merge touched (`sdd-check.sh drift`) is stale: `.autopilot/sync-verify` keeps the
   old verdict, and the next step is `verify` (`merged-stale`).

The step then goes on in the same tick when the merge left it what it was; a merge that turned it into another
session (a `deliver` into a `verify`) ends the tick with `OUTCOME advanced sync` (the comment `sync done`) — the next
tick's pick estimates that session. A failed `git fetch` skips the sync for that step (a `WARN`).

**A conflict:**

| `conflicts` | What happens |
| --- | --- |
| `park` (default) | `git merge --abort`; `needs-human` listing the conflicting files. Merge `origin/<base>` into the branch yourself, push it, remove `regent-needs-human`: the next step fast-forwards to your push and goes on |
| `session` | the merge stays in progress for one session `sync` — the prompt `Unattended: resolve the merge conflicts with <base> in <files>, keeping both sides' behavior; run the narrow tests of the touched modules; commit.`, the `apply` [write profile](#permissions) (checked against what the resolution changed, not the base's files), the "Merge conflicts" rule of `context/autopilot-steps.md`. It advances when the merge is committed; then `verify` (a `PASS` before it is stale). A conflict that needs a product decision → `NEEDS HUMAN` |

**In review.** An issue in `regent-review` (no rework round due) is a `sync` candidate when `origin/<base>` is not in
its branch (local refs after one `git fetch` per tick — no API call while it is up to date) and `mr-status` says the
MR is open and **not mergeable**; a mergeable MR is left alone (`SKIP <key> regent-review (the MR is open) — behind
<base>, MR open mergeable=yes`). It ranks with the work in flight, costs nothing (`conflicts = session`: one apply
task's estimate). The runner makes the worktree from the branch, claims the issue, removes `regent-review` and runs
the step as above: a clean merge whose verdict holds goes straight to the delivery — push, the MR updated, the comment
`Regent autopilot: released on <host>, branch … — up to date with <base>` (not `delivered`: review comments since the
last delivery still count for a [rework round](#review-and-ci-feedback)), `+regent-review`; a stale verdict runs
`verify` first; a conflict parks it (`regent-needs-human`; the issue comes back as work in flight). Trello and Jira have no
merge requests: no sync of issues in review there (in-flight branches are synced).

The sync's new worktree starts with the issue's stored [audit log](#audit-log), as a rework round's does: the
redelivered MR keeps its "What autopilot ran" block (with a new checksum line), a session of the sync appends to the
log, and the checksums of the earlier deliveries still verify.

**An archived branch.** With `archive = in-mr` the archive commit lives in the MR, so two open PRs may edit the same
`ai/specs/` file. The first one merged wins; the second turns not mergeable, is picked as `sync`, and the un-archive
removes its spec edits, so the merge is clean; the preflight renumbers an ADDED REQ whose number the first PR took;
the tick ends `advanced sync`, and the next tick archives again and releases the MR (one archive state at the end).
It parks with `NEEDS HUMAN` when the revert conflicts, when the preflight reports an ERROR other than an ADDED
collision, or on a code conflict with `conflicts = park` (the un-archive commit is pushed with the parked branch).

`sync_base = off` merges nothing (the base plan's behavior); an archived branch stays archived. Shadow mode does no `git fetch` and no merge: an issue
in review that is not mergeable is picked as `sync` once and assumed done.

## Archive

A merged change must not stay in `ai/changes/`: `/regent:archive` merges its delta specs into `ai/specs/`, writes the
History row, judges the retrospective and moves the change to `ai/changes/archive/`. Autopilot can do it in one of
three ways, set by `archive` (default `off`):

| `archive` | When | Where | Result |
| --- | --- | --- | --- |
| `off` | a person runs `/regent:archive` | after the merge, on a branch from the base | the person's own archive MR |
| `mr` | after a person merged autopilot's MR | a session on a new branch from the base | a small MR `docs: archive <change>` ([after the merge](#after-the-merge-archive--mr)) |
| `in-mr` | after `/regent:verify` PASS without drift, before the MR is opened | the change's own branch, in its worktree | one commit `chore: archive <change>` in the MR itself ([in the MR](#in-the-mr)) |

With `in-mr` the specs reach the base together with the code they describe, and the MR needs no follow-up. Trello and
Jira have no merge requests, so `mr` finds nothing there (`doctor` warns); `in-mr` needs only the branch and works on
every tracker.

### In the MR

`archive = in-mr` adds one step between `verify` and `deliver`: **apply → verify → archive → deliver**. The next-step
rule ([steps](#steps)) sends a verification with Verdict PASS and no drift to `archive`; the pick is `PICK <key> archive
est=<usd> …` — an issue's own step under the issue's key, in the issue's worktree, with its attempts, per-task budget
and ledger row. The session is `/regent:archive <change> — unattended, in the MR: the change branch, before the merge`
with the write profile `archive` (`ai/specs/**`, `ai/changes/**` — [permissions](#permissions)) and the step rules of
`context/autopilot-steps.md`. The change branch is the skill's own place, so its Step 0 branch check passes; the
unattended gates are those of the table under [after the merge](#after-the-merge-archive--mr).

The archive and the delivery happen in the same tick, so the base cannot move between them. After the judgement says
`advanced`, the runner:

1. squashes the session's commits into **one** commit, `chore: archive <change>`, with the trailer
   `Regent-Archive: <change>` (the repository's own hooks run); a merge commit among them → `NEEDS HUMAN`;
2. keeps the retrospective line in `.autopilot/retro` and the park rule's scope findings (`scope = warn`, read before
   the session, since `sdd-check.sh diff` cannot see a moved change) in `.autopilot/scope-warn`;
3. ends the step with `OUTCOME deliver archive`: the push and the MR follow at once. The MR description gets a
   `## Archive` block — the archived directory, the `ai/specs/` files the branch changed, the History row(s) and the
   retrospective line — and the delivery comment ends with ` · archived in the MR`. The issue goes from
   `regent-working` to `regent-review`.

**All or nothing.** Any other outcome — `retry`, `needs-human`, `failed`, a limit, a stop, a write outside the profile —
rolls the branch back: the uncommitted files are set aside under `.autopilot/set-aside-*`, then `git reset --hard` to
the commit the step started from (the commits were never pushed). The report says `rolled back <n> archive commit(s),
tip was <sha>`. A failed archive parks the issue like any other step (`regent-needs-human` or `regent-failed`, the
comment, the rolled-back branch pushed); a retry keeps the worktree. The branch never carries half an archive. When the
reset itself fails (a stale `.git/index.lock`, say), the scope marker `.autopilot/scope-violation` stays (it is written
when the step had none) so that nothing is pushed, and the report says the commits could not be rolled back and where
to roll the branch back to. The rollback wording is in that one place: the report of a rolled-back step has no "removing the
label sets them aside" or "the commits stay on the branch" text.

**Archived already.** The next-step rule looks at the branch first, whatever `archive` says now: `ai/changes/<change>/`
gone and the archived directory committed → `deliver` ("archived in the MR"); moved but not committed (a killed
session) → `archive` again, after the set-aside. The PR ends with exactly one archive state.

**Un-archive.** Work on a change that is archived (a [rework round](#review-and-ci-feedback), a
[sync](#staying-current)) first reverts the archive: the newest first-parent commit with the trailer
`Regent-Archive: <change>` (else the one that deleted `proposal.md` when its subject is `chore: archive <change>`) is
undone with `git revert` — autopilot never force-pushes, never resets a pushed branch — as `chore: unarchive <change>`
(a short header, for a repository with a commit-header limit), the body line `Unarchived for <why>.` and the trailer
`Regent-Unarchive: <sha>`. The archive commit must be one non-merge commit that moves the change, the worktree must be
clean, and the revert must apply; else autopilot parks with `NEEDS HUMAN` ("the archive of <change> is not one autopilot
commit — revert it yourself", or the files and git's own last lines, when the revert fails — it may conflict when a
person's later commit touched the same lines of `ai/specs/`; a person's edit inside the archived directory reverts
cleanly, since git follows the rename). After the work, the step is `archive` again.

**"Archived" means archived on this branch.** The next-step rule counts a change as archived only when a commit of the
branch itself (`origin/<base>..HEAD`) carries the trailer `Regent-Archive: <change>` (or is `chore: archive <change>`),
or when the archived directory is not on `origin/<base>`. A reopened issue on a fresh branch from a base that already
holds the archive starts again at `propose`.

**Local tracker or ignored `ai/`.** With `ai/` ignored by git (`doctor` reports an ERROR) there is nothing to commit:
the in-MR archive fails the judgement and the issue parks with `NEEDS HUMAN`.

**Safety net.** With `archive = in-mr` (GitHub and GitLab) the [merged-MR check](#after-the-merge-archive--mr) still
runs: a branch that was merged **without** its archive — merged before you switched modes, or with the archive
undone — is a candidate while its change is on `origin/<base>`. A branch whose archive went in with it has no change on
the base and is skipped.

### After the merge (`archive = mr`)

After a person merges autopilot's MR, the change still sits in `ai/changes/` until someone runs `/regent:archive`.
With `archive = mr` the runner does it: a session `/regent:archive <change>` on a branch from the base, then a small MR
`docs: archive <change>`.

**Candidates.** At most once per hour (`<project>-<checksum>/archive.checked`) the tick fetches `origin` and asks the
tracker for the merged MRs/PRs whose branch starts with `branch_prefix` (`mr-merged`, the newest 50). A merged branch
`<branch_prefix><change>` is a candidate while its `ai/changes/<change>/` is still on `origin/<base>` and no branch
`<branch_prefix><change>-archive` is on the remote (its archive MR is open, or a person closed it). The list goes to
`archive.queue`; between two checks the ticks read it without an API call. An archive that started (its worktree
`wt/_archive-<change>` exists) is a candidate every tick. Ranking: after the work in flight (and the rework and sync
rounds), before the first new issue — `PICK <change> archive est=<usd> …`, the change name as the key (the ledger, the
per-task budget, `ticks.log`). Estimate: the median of the project's `archive` runs, else 1/1.5/2.5 USD for S/M/L
(the size from the change's tasks.md on the base). Trello and Jira have no merge requests: no archive after the merge there.

**The step** (`archive_run` in `scripts/autopilot/step.sh`): the worktree `wt/_archive-<change>` on a new branch
`<branch_prefix><change>-archive` from `origin/<base>`; the session `/regent:archive <change>` with the write profile
`archive` (`ai/specs/**`, `ai/changes/**` — [permissions](#permissions)) and the step rules of
`context/autopilot-steps.md` for the skill's gates:

| Skill step | Unattended |
| --- | --- |
| Step 0 — on the default branch? | no: the runner's branch from the base passes; `git fetch` is skipped (the runner fetched) |
| Step 0 — `drift` WARN; ADDED number collision | go on, named in the report; `sdd-check.sh renumber` as the skill says |
| every STOP (no PASS, a blocking marker, a preflight ERROR, open tasks) | `NEEDS HUMAN` quoting it |
| 2b — the spec-writer's OPEN QUESTIONS | a number collision → renumber; any other → `NEEDS HUMAN` |
| 3 — the usage record | skipped (`usage.md: off (autopilot)`) |
| 3.5 — the retrospective | judged from the change's artifacts and `git log`; a finding's action proposed, never run; the report's `## Retrospective` holds `NO FINDINGS` or `FINDING: … → <action>` |
| 5 — keep, push or discard the branch | skipped: the runner pushes |

The judgement is the normal one ([steps](#steps)), with this expected state: `ai/changes/<change>/` gone, a committed
`ai/changes/archive/<date>-<change>/`, and `sdd-check.sh postmerge <change>` passing on the merged `ai/specs/` (run on a
copy, since the script reads the change under `ai/changes/`). `advanced` → push and the MR `docs: archive <change>`:
the History row(s) the session added and the retrospective line as the description, with the
[audit log](#audit-log) block; the worktree removed. `needs-human` or `failed` → the change goes to
`<project>-<checksum>/archive.parked` (no further try; a line `change<TAB>epoch<TAB>outcome<TAB>reason<TAB>issue key`, the last two optional) and, on GitHub and GitLab, the issue whose number starts the
change name gets the report as a comment and `regent-needs-human`. Archive it yourself (`/regent:archive <change>` on a
branch from the base, merged through an MR), or fix the cause and delete the change's line from `archive.parked`. An
attempt (`retry`) keeps the worktree: the next tick goes on with it; an earlier session that moved the change but left
the archive incomplete → `needs-human`; one that archived it but did not end `DONE` → the MR without another session.
The archive MR does not count against `wip.max_open_mrs`: GitHub's and GitLab's `mr-open` leave out an open MR whose
branch ends in `-archive` **and** whose title starts `docs: archive ` (both, since a change name alone may end in
`-archive`), so housekeeping never holds back a new issue.

Shadow mode: the merged MRs are read (the check's files live in the shadow directory), the archive is picked once and
assumed done; no worktree, no push.

## Dependencies between issues

An issue that must wait for others says so in its body, one line per list (`scripts/autopilot/queue.sh`):

```
Blocked by: #12, #14
Depends on: https://git.example.com/acme/app/-/issues/15
```

The label is case-insensitive (`Blocked by:` or `Depends on:`), may start the line after `-`, `*`, `>` or inside
`**…**`; several lines add up. The list is comma or space separated, and its first word that is not a key ends it, so
`Blocked by: #12 (the API first)` names 12 only and `Blocked by: none` names nothing. A key is `#12`, `12`,
`GROUP-12` (→ 12) or a URL — its last path segment, so a link to another repository's issue is read as this one's
number; on Trello a card's short link (8 letters or digits) or its URL (the link after `/c/`); on Jira an issue key
in any case (`proj-7` → `PROJ-7`, another project's too) or a URL `…/browse/<KEY>` — `#12` and a bare number are no
Jira keys. On Jira the issue's own inward *Blocks* links count as well: `show` adds them as a `Blocked by:` line.

The issue is runnable only when every key it names is **closed**: a key that is in the tick's `list` is open (no API
call); any other is asked with `state <key>`, once per tick however many issues name it. The issue text is read
with `show` and its keys kept in `<project>-<checksum>/blockers/<key>` with the issue's `updated` time — read again
only when that changes, so a tick costs no `show` for an issue nobody touched. The check covers new issues and work in
flight alike (a line added later stops the next step); an issue in `regent-review` is not checked, nor the
[morning report](#the-morning-report)'s queue (its "Next" counts a blocked issue too: the report makes no call beyond
its `list`).

| Case | Tick line | What a person does |
| --- | --- | --- |
| a named issue is open | `SKIP <key> blocked by 12, 14` | nothing — the issue starts once they are closed (an MR with `Closes #12` closes it when merged) |
| a named issue does not exist (`state` says `none`) | `SKIP <key> blocked-unknown (99 does not exist)` | fixes the line; no comment, no label |
| the issue names itself, or the lines of the listed issues form a cycle | `SKIP <key> blocked-unknown (blocked by itself)` / `(a cycle of Blocked by lines)` | fixes the lines |
| the `show` or `state` call failed | `SKIP <key> blocked (…)` | nothing — the issue waits, the tick goes on with the others |

Shadow mode runs the same check (`show` and `state` only read): a blocker the shadow run delivered is still open
in the tracker, so its dependents stay blocked in the shadow plan.

## Large issues

An issue bigger than its size ceiling (`max_size`, or `max_size.<type>` — [per issue](#per-issue)) is not built as one
change. The propose session writes the Draft as usual; when the `Size:` of its tasks.md is above the ceiling, it ends
`NEEDS HUMAN` (the question: split as proposed?) followed by a split proposal in a fixed format (the Records of
`context/autopilot.md`):

```
## SPLIT PROPOSAL
### 1. Tags on notes
Add and remove tags on a note; list notes by tag.
### 2. Search notes
Case-insensitive search over title and body.
```

2–6 children, numbered `1.`, `2.`, … in the order to build them, each with 1–3 scope lines. The runner reads the
section (`scripts/autopilot/queue.sh`) only when the Draft's size really is above the issue's ceiling, into
`.autopilot/split.tsv` of the worktree. A section it cannot read (one child, seven, out of order, no scope line, four
scope lines) — or none — leaves the ordinary `needs-human` park, with a line saying why in the comment.

| `split` | What happens |
| --- | --- |
| `propose` (default) | the parking comment holds the report and the proposal and asks for **`/regent approve-split`**; the oversized Draft is **not pushed**. The command (by an allowed author, on the parked issue) creates the children; answering in a comment and removing `regent-needs-human` instead goes on with the issue as one change (the next propose reads the answer) |
| `auto` | the children are created at once, in the same tick (`outcome=split`, exit 0) — nothing waits for a person. A `create` that fails half-way falls back to the `propose` park: `/regent approve-split` then creates only the missing children |
| `off` | the ordinary park: the branch pushed, the comment with the report (the proposal in it is text only) |

**Creating the children** — one `create` per child, in order: its title; a body with the scope lines, `Part <n> of <m>
of #<parent> — <parent title>.` and, from the second child on, `Blocked by: #<previous child>`
([dependencies between issues](#dependencies-between-issues)), so the children run one after another; the labels: the
opt-in label, the parent's labels that are a `type.<type>` candidate and `regent-spec` when the parent has it (it
only lowers the autonomy) — a native type is not copied: a child of a Jira Bug without a `bug` label is a feature
unless a person labels it. Each created key is kept (`.autopilot/split.created`), so a retry never makes a child twice.
Then the parent gets a checklist comment (`- [ ] #13 — <title> (blocked by #12)`), `+regent-epic −regent-needs-human
−regent-working` — an epic is never runnable (`SKIP <key> regent-epic`) — and its worktree is removed (the logs kept
under `done/`) and the Draft's branch deleted locally, never pushed. Trello: the children are cards in
`status.todo` (or the board's first open list), linked by their card URLs. Jira: the children are plain issues of
`jira.issue_type` (default `Task`, no Epic or sub-task), linked by their keys.

The children are written by the bot account, whose login is not in `allowed_authors`. The host that created them
admits them by key (`<project>-<checksum>/split.children`). Every other host admits a child when all of these hold: its
author is the token's own login (`whoami`, cached for a day in `<project>-<checksum>/whoami`), its text holds the line
`Created by Regent autopilot from the split proposal of #<parent>` (one `show` per child, cached by its `updated` time
in `children/`), and that parent is in the same tick's `list` with `regent-epic` and an author of `allowed_authors`. A
child admitted that way is added to the host's `split.children`. Nothing else the bot wrote is admitted — the report
issue and a `regent-chore` issue have no epic parent. The morning report's "Next" counts only the children of
`split.children` (it makes no `whoami` or `show` call).

Shadow mode runs no session, so it never splits; it skips an epic and reads no commands.

## Idle chores

When a tick finds **nothing runnable** — no issue in the queue at all (a blocked issue, a parked one or an epic does not
count; one waiting for `wip.max_open_mrs` does), no rework, sync, archive or triage candidate, and nothing held back
by the budget — it may run one chore of `idle.chores` (default: none), each at most once per `idle.every_days` (default
7) per project and host: the timestamp `<project>-<checksum>/chore.<name>` is written when the chore starts, whatever
its outcome. The chores are tried in the order of `idle.chores`; one that ran too recently prints `SKIP chore-<…> idle
chore: ran <n> d ago`. The chore is the tick's pick: `PICK chore-stale stale est=0.00 …` or `PICK
chore-deps-<date> dependency-update est=<usd> …` (the key in the ledger and `ticks.log`).

| Chore | Work | Cost |
| --- | --- | --- |
| `stale` | `sdd-check.sh stale` on `origin/<base>` (the detached worktree `wt/_triage`): commits that changed the files of archived changes outside the SDD cycle. A non-empty list → the open issue titled `Regent: files changed outside the cycle` with the label `regent-chore` (found by `labeled` and its exact title) gets a comment with the new list — only when the list differs from the one on the issue (its newest list comment, else its body); no such issue → a new one (`create`, label `regent-chore` only, never the opt-in label), unless the list equals the last one reported (`stale.reported`): a person closed that issue. An empty list stays silent | none — no session |
| `dependency-update` | a worktree on `<branch_prefix>chore-deps-<date>` from `origin/<base>`, the session `/regent:dependency-update — unattended, on branch …` with the `apply` [write profile](#permissions) and its [unattended rule](#unattended-rules); the [dependency park rule](#park-rules) does not apply to that branch. The runner checks that the session's last `make check` came after its last commit and passed (its `tool_result` in the stream) — no such run → an attempt (the chore stays in flight: its worktree is taken up by the next idle tick, before the timestamp counts). Advanced with commits → push and the MR `chore: update dependencies (<date>)` with the session's report; without a commit (nothing approved) → no MR, the branch deleted; `needs-human` / `failed` with commits → a draft MR with the report for a person, without → the report in the tick's log only; a write outside the profile → not pushed, the worktree kept | estimated as a whole M `apply` (6 tasks × the per-task estimate); it needs an MR slot under `wip.max_open_mrs` |

A chore that does not fit the remaining budget, or a dependency update without an MR slot, is skipped (`SKIP …`);
the tick exits 10. Shadow mode picks a chore, writes its timestamp in the shadow directory and assumes it done — no
worktree, no session, no issue.

## The window and "24 h"

`schedule.window` is local time and may cross midnight: with `22:00-07:00` a tick at 02:00 Tuesday belongs to the
window that started on Monday, so `schedule.days` is checked against Monday. Equal start and end (`00:00-00:00`)
is the whole day, on the days of `schedule.days`. Inside the window `AUTOPILOT_PHASE=window`. Outside it
`schedule.outside` decides:

- `off` (default) — the tick does nothing (exit 11). Your daytime use of the account is left alone.
- `reduced` — the "24 h" mode: the tick goes on with `AUTOPILOT_PHASE=outside`, and no step starts once the
  account's 5-hour use reaches `limits.five_hour_stop_outside` (default 40 %) instead of `limits.five_hour_stop`
  (85 %) — the rest is left to you.

The schedule fires every 15 minutes around the clock either way; the window is the tick's decision, so you change
it in `ai/autopilot.conf` without reinstalling the job. `autopilot.sh status` shows the phase now and the current or
next window.

**The machine must be awake.** A sleeping Mac runs no tick (launchd runs one missed interval on wake). On a Mac on
power, keep it awake for the night with `caffeinate -s` in a terminal (it ends with Ctrl-C), or give autopilot a
server: a Linux machine with a systemd user timer and `loginctl enable-linger <user>`, so the timer runs without a
login session, and `claude setup-token` for the login ([Setup](#setup) step 4).

## Choosing the budgets

The [limits](#limits) stop a tick on two kinds of numbers. The percentages (`limits.*_stop`) are the account's own
5-hour and weekly use as Claude Code reports it — the account-wide truth, your daytime sessions included. The USD
budgets (`budget.*`) are autopilot's own ledger in API-equivalent dollars (`total_cost_usd` of each session) — the
fallback when no rate-limit event arrives, and a ceiling on what one night may take.

| Key | Default | How to choose |
| --- | --- | --- |
| `budget.per_step_usd` | 8 | the `--max-budget-usd` of one session (lower when less is left of `budget.per_task_usd` or of the limits); a step may overshoot it by one turn. A typical M `propose` costs 4, an `apply` task 1.5 |
| `budget.per_task_usd` | 25 | the circuit breaker for one issue (→ `regent-failed`); about 2× what a whole M change costs in your project (`scripts/usage.sh`) |
| `budget.five_hour_usd` | 15 | what one 5-hour slice of the night may spend; the shadow report's `peak 5 h` shows what a night needs |
| `budget.weekly_usd` | 150 | the busiest night's spend × the nights you run, with room for your own use; a new issue starts only when its whole-cycle estimate fits what is left |
| `limits.five_hour_stop` / `_outside` | 85 / 40 | the 5-hour use (%) at which no new step starts inside / outside the window |
| `limits.weekly_stop` | 80 | the weekly use (%) at which no new step starts — keep room for your own week |
| `limits.expire` / `limits.expire_minutes` | off / 30 | the last minutes before the five-hour reset: `fit` prices a step at its estimate × 1.0, `step` also allows one step per reset past `limits.five_hour_stop` ([the expiring window](#the-expiring-window)); no budget above is ever passed. Leave it `off` until the estimates are calibrated (`autopilot.sh estimates`, a ratio near 1) and a shadow week with `step` shows windows that end unspent |
| `limits.weekly_expire` / `_minutes` / `_stop` | off / 120 / 99 | the last minutes before the weekly reset: `fit` prices a step at its estimate × 1.0, `step` also stops at `limits.weekly_expire_stop` instead of `limits.weekly_stop` ([the expiring weekly window](#the-expiring-weekly-window)). Keep the stop below 100: at 100 % your own sessions are blocked until the reset too |

With several projects on one machine, set the 5-hour and weekly budgets once in the secrets file
([several projects](#several-projects-on-one-machine)); the two per-issue keys stay in each project.

The way to set them is a [shadow week](#trying-it-without-risk): many `budget-5h` blocks with few steps → the 5-hour
budget is the bottleneck; many `five-hour` / `weekly` blocks → your own use already takes the account's limits.
After live nights, `autopilot.sh estimates` compares the estimates with the real cost
([calibration](#calibrating-the-estimates)).

When to turn on `limits.expire`: `fit` trades the 30 % margin for spend, so it pays when the estimates are calibrated
and the shadow report's `expiring:` line shows picks that a 1.3 margin would have skipped; `step` pays when the
five-hour stop is what ends your nights (many `five-hour` blocks in the last half hour of a five-hour window) and
nobody works at that hour. Both cost attempts: a session stopped by its cap counts as one.

## Scheduling

`autopilot.sh schedule print|install|remove [--every MIN]` manages one OS job per project that runs
`autopilot.sh tick` every `MIN` minutes (default 15, 1–1440) — whatever the window says: the tick's gate decides
(`scripts/autopilot/schedule.sh`). Run it in the project root, with a valid `ai/autopilot.conf`. For several projects,
one job runs them all: `schedule install --all` ([several projects](#several-projects-on-one-machine)).

| OS | `print` shows | `install` / `remove` |
| --- | --- | --- |
| macOS | a launchd agent `~/Library/LaunchAgents/com.regent.autopilot.<project>-<checksum>.plist` (`StartInterval`, `WorkingDirectory` = the project, the absolute paths of `bash` and `autopilot.sh`, `StandardOutPath`/`StandardErrorPath` = `schedule.log`) and `launchctl bootstrap gui/<uid> <plist>` | install writes the plist and bootstraps it (an installed job is booted out first, so install also updates); remove: `launchctl bootout gui/<uid>/<label>` and the plist deleted |
| Linux | a systemd user service + timer `~/.config/systemd/user/regent-autopilot-<project>-<checksum>.{service,timer}` (`OnUnitActiveSec=<MIN>min`; exits 3, 10, 11, 12 count as success) and `systemctl --user enable --now …timer`; a crontab line as the alternative | install writes both units, `systemctl --user daemon-reload`, `enable --now`; remove: `disable --now`, both files deleted, `daemon-reload` |
| Windows (Git Bash) | the `schtasks /Create` command for `cmd.exe` | not available (exit 2) — run the printed command; and see [isolation](#isolation): use WSL2 |

The job's environment is the `PATH` of the shell you install from (launchd and systemd start jobs with a minimal
one, without `claude` or `jq`) plus `REGENT_AUTOPILOT_HOME`, `REGENT_AUTOPILOT_ENV` and
`REGENT_AUTOPILOT_PLUGIN_DIR` when set — never a secret: the tick reads those from the secrets file. Its output goes
to `~/.cache/regent/autopilot/<project>-<checksum>/schedule.log`; the one-line summary of every tick also to
`ticks.log` ([Troubleshooting](#troubleshooting)).

systemd takes the project and log paths as written: spaces, `%` and `$` are fine, but on Linux `print` and
`install` refuse a path holding `"`, `\` or a newline, or ending in white space (exit 2) — move the project or the
autopilot home.

**Run `schedule install` again** after a plugin update (the job names the plugin's versioned directory, which an
update replaces), after `claude` or `jq` moved (a new `PATH`), and to change `--every`. `schedule remove` before
deleting the project. A macOS agent runs only while you are logged in; a Linux user timer without a login session
needs `loginctl enable-linger`.

Check that it runs: `launchctl print gui/$(id -u)/com.regent.autopilot.<project>-<checksum>` (macOS) or
`systemctl --user list-timers` (Linux), and a new `TICK` line in `ticks.log` every interval.

**No launchd, no systemd** (a container, a minimal server): `schedule loop [--every MIN] [--all]` is the job without
a scheduler — it runs `tick` (or `tick --all`) every `MIN` minutes in the foreground, appending to the same
`schedule.log`, and installs nothing. Start it detached in the project root, in the shell whose `PATH` has `claude`
and `jq`:

```bash
setsid nohup bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot.sh schedule loop >/dev/null 2>&1 &
```

It ends with its process: start it again after a restart (or make it the container's command) and after a plugin
update (it runs the versioned directory). `kill` stops it; `autopilot.sh stop` only pauses the ticks.

## Several projects on one machine

A server that works for several repositories runs **one** job, `autopilot.sh tick --all`, instead of one job per
project: one schedule, one shared budget, and a priority between the projects (`scripts/autopilot/projects.sh`).

**The projects file** — `~/.config/regent/autopilot.projects` (`REGENT_AUTOPILOT_PROJECTS` overrides the path), one
line per project, `#` comments and blank lines allowed:

```
# path <TAB> priority (1 runs first, 9 last)
/srv/repos/billing	1
/srv/repos/website	5
```

Each path is absolute, a directory with `ai/docs/` (an SDD project), listed once; spaces in place of the TAB work
too. No two projects may share a directory name (`/srv/a/app` and `/srv/b/app`): the ledger and `ticks.log` tell
projects apart by that name, so their spend would mix — the second line is an error naming both lines. An invalid
line is an `ERROR <file>:<line> <text>`, and `tick --all`, `status --all`, `report --all` and `schedule print|install --all`
exit 2 without touching any project (`schedule remove --all` needs no valid file).
Every project keeps its own `ai/autopilot.conf` — `enabled`, the window, the tracker, autonomy, the labels — and
runs in a process of its own in its directory, with its own SDD directory (the check of `<dir>/docs/` above too).

**One tick over all projects**, in this order (exit codes as [`tick`](#commands)):

1. The global lock `<autopilot home>/all.lock` (a second `tick --all` exits 11; stale after 6 hours, like a
   project's lock).
2. Per project, by priority: its own gate exactly as a [`tick`](#commands) runs it — `enabled`, the
   [remote stop](#controlling-autopilot-from-the-tracker), its lock, its comment commands, the kill switch, its
   [morning report](#the-morning-report), its window — then the probe and the limits, then its best candidate
   (`select --print`, below). A project whose gate is closed (disabled, outside its window) is left out with its usual
   `TICK 11` line; one with a config or tracker error ends with `TICK 2` and the others go on. A project in
   [shadow mode](#trying-it-without-risk) runs its whole shadow tick here and is never a candidate for the real
   step.
3. The kill switch (`stop`, or a remote stop that one of the projects just read) → exit 11.
4. The candidates in order: **work in flight first** (an issue with a worktree on this host, its rework round or
   sync, an archive in flight), then new work (a new issue or its triage, an archive of the queue), then idle work
   (an [idle chore](#idle-chores), a leftover [triage](#triage)) — so an idle chore of one project never beats a
   runnable issue of another; within a class the project's priority, then the issue's `priority` rank, then
   the oldest issue.
5. The first candidate's project runs `tick` (without the remote stop, the commands and the report — they ran in
   step 2): **one step in all**. When that tick picks nothing after all (the queue changed, another tick holds the
   project's lock), the next candidate gets the turn.

The output has a `== <project> (priority <n>): <path>` block per project, a `candidate:` line for each, and ends
with `ALL <exit> projects=<n> candidates=<n> winner=<project> picked=<key> step=<step>`, also appended to `ticks.log`
(with `*` in the project column). The winner's own `PICK` and `TICK` lines are in `ticks.log` as for a single
project.

**The budgets.** The ledger is one for the machine already (a project column per line), so every project's
[limits](#limits) count every project's spend. Two variables of the secrets file make the 5-hour and weekly budgets
one number for the machine — they replace every project's `budget.five_hour_usd` and `budget.weekly_usd` when set
(in a single-project `tick` too):

```sh
REGENT_BUDGET_FIVE_HOUR_USD=20
REGENT_BUDGET_WEEKLY_USD=200
```

A value that is not an amount fails closed: every tick exits 2 (`doctor` names it). `budget.per_task_usd` and
`budget.per_step_usd` stay per project — the winner's own values cap its step. `autopilot.sh limits` says which
budget is in force (`(budgets: REGENT_BUDGET_FIVE_HOUR_USD, budget.weekly_usd — every project of this machine)`).

**Secrets per project.** Next to the env file, `autopilot.d/<project directory name>.env` (for
`~/.config/regent/autopilot.env`: `~/.config/regent/autopilot.d/billing.env` for `/srv/repos/billing`) holds that
project's own values — a convention, no config key; the directory name is unique among the projects already. It
takes the same names as the global file, for example `REGENT_TRACKER_TOKEN` (a bot account per project, or projects
on different trackers), `REGENT_GIT_TOKEN`, `REGENT_REPORT_WEBHOOK`. Precedence: a variable set in the environment,
then the project file, then the global file. The names a process took from a file are passed on as file-derived
(`REGENT_AUTOPILOT_ENV_SET`), so each project's half of `tick --all` (and `status --all`) reads its own file again —
another project's value never carries over. `REGENT_BUDGET_*` in a project file is ignored (the budgets are the
machine's) with a `doctor` WARN. `doctor` checks the file's mode (600, else ERROR), says which file set the tracker
token (`OK REGENT_TRACKER_TOKEN set (from <file>)`), and warns about a name that is none of the runner's secrets
(`ANTHROPIC_API_KEY`, `REGENT_TRACKER_TOKEN`, `REGENT_TRELLO_KEY`, `REGENT_GIT_TOKEN`, `REGENT_GIT_USER`,
`REGENT_REPORT_WEBHOOK`) or `CLAUDE_CODE_OAUTH_TOKEN`: only those are kept from the sessions and the project's code
([isolation](#isolation)). Sessions cannot read or edit the whole `autopilot.d/` directory.

**Commands with `--all`** (from any directory):

| Command | What it does |
| --- | --- |
| `tick --all` | the tick above |
| `status --all` | the projects file, the global lock, the kill switch, the budgets in force; per project its `status --tracker` and its candidate; then `order now` — the candidates as `tick --all` would take them |
| `report --all [--window YYYY-MM-DD]` | one [morning report](#the-morning-report) with a section per project (each project's own report, one heading level down). The automatic report after a window stays per project, delivered by each project's own `report` key |
| `schedule print\|install\|remove --all [--every MIN]` | one OS job for all projects: launchd label `com.regent.autopilot.all`, systemd units `regent-autopilot-all.{service,timer}`, running `autopilot.sh tick --all` with no working directory; its output in `<autopilot home>/schedule-all.log`; `REGENT_AUTOPILOT_PROJECTS` goes into the job's environment when set. `install --all` warns about a single project's job that is still installed — remove it, or that project ticks twice |

`autopilot.sh select --print` (in a project) prints the project's best candidate now as one TSV line —
`class <TAB> priority rank <TAB> created <TAB> key <TAB> step <TAB> estimate`, class `0` in flight, `1` new, `2` idle —
or nothing (exit 10 nothing runnable, 12 nothing fits the limits, 2 an error); its `PICK` / `SKIP` lines go to
stderr. It has no side effect: no tracker write, no claim, no answers file in a worktree, no cache, no `git fetch`,
no file in the autopilot home. It reads the live queue whatever `mode` says.

**A server, step by step:**

1. A separate OS user for autopilot (its own home: the worktrees, the transcripts and the ledger stay apart from
   any person's), with `git`, `jq`, `curl` and `claude` on its `PATH`.
2. `claude setup-token` as that user, the token as `CLAUDE_CODE_OAUTH_TOKEN` in the env file.
3. The env file `~/.config/regent/autopilot.env` (mode 600): the token, `REGENT_TRACKER_TOKEN` of the
   [bot account](#bot-account), and the shared budgets; a project with its own bot account or tracker gets
   `~/.config/regent/autopilot.d/<project directory name>.env` (mode 600) with its own `REGENT_TRACKER_TOKEN`
   (secrets per project, above).
4. Each project cloned, with its `ai/autopilot.conf`; `autopilot.sh doctor` in each project until `RESULT: OK` — it
   names the file that set each project's token.
5. The projects file, then `autopilot.sh status --all` — every project listed, the order as you expect it.
6. `autopilot.sh schedule install --all` (and `schedule remove` in a project that had a job of its own); on Linux
   `loginctl enable-linger <user>`.
7. The next morning: `autopilot.sh report --all`, and the `ALL` lines in `ticks.log`.

## The morning report

After a night you should not need the tracker and the logs to learn what happened. The first tick after a window
ends writes a report of that window (`scripts/autopilot/report.sh`):

```markdown
# Regent autopilot · app · window 2026-11-16 22:00 – 2026-11-17 07:00

## Needs you

- [#3](https://github.com/acme/app/issues/3) Fix login — needs a person: 2 questions; answer in a comment, then remove `regent-needs-human`
- [#6](https://github.com/acme/app/issues/6) New export — Draft proposal to review: https://github.com/acme/app/pull/40; accept it with `regent-approved`

## Delivered

- [#2](https://github.com/acme/app/issues/2) Add ping — MR: https://github.com/acme/app/pull/41

## In progress

- [#4](https://github.com/acme/app/issues/4) Refactor auth — last step `apply` (advanced) · tasks 2/3
- [#8](https://github.com/acme/app/issues/8) Search notes — no step in this window — on server-b: apply done · ≈ $1.00 · 2/5 · server-b (2026-11-17T03:00:00Z)

## Failed

- [#5](https://github.com/acme/app/issues/5) Big change — apply exceeded budget.per_task_usd ($25)

## Spend

- this window: $3.76 in 2 sessions
- last 5 h at the window end: $4.50 of $20 (budget.five_hour_usd)
- last 7 days: $16.76 of $100 (budget.weekly_usd)

## Limits

- 2 ticks blocked by limits, for ≈ 0h 45min — `autopilot.sh limits` shows the reason

## Next

- 2 issues runnable — est $24.50 to finish (a new issue: its whole cycle; one in flight: the steps it has left)
```

| Section | From |
| --- | --- |
| Needs you | the tracker's `list`: issues with `regent-needs-human` (the number of questions in the `NEEDS HUMAN` report of the issue's worktree on this host) and with `regent-spec-review` but not `regent-approved` (the draft MR from `ticks.log`) |
| Delivered | the window's `deliver` outcomes in `ticks.log`, the MR link from the `MR` line the runner logs when it opens an MR |
| In progress | issues with `regent-working`: the last step of the window, the tasks done in the worktree; for an issue this host did not pick in the window (another host works on it), one `comments` call — at most 10 per report — adds ` — on <host>: <first line of its newest runner comment, 120 characters> (<created>)` (the host of its newest `started on` claim) |
| Failed | issues with `regent-failed` and the first line of their last report; the window's ticks that ended with exit 2 |
| Spend | the ledger: this project's spend in the window and its sessions; the rolling 5-hour and 7-day sums at the window's end (every project, as the [limits](#limits) count them) against `budget.five_hour_usd` and `budget.weekly_usd`; the steps picked in the [expiring weekly window](#the-expiring-weekly-window) |
| Limits | the window's ticks that exited 12, and how long the block lasted (until the next tick that did not exit 12) |
| Next | the runnable queue now and its estimate: a new issue its whole cycle, one in flight the steps it has left ([the estimates](#tick)) |

An empty section is left out. A window with no activity — no step picked, no tick blocked or failed, no session
spend — is one line: `Regent autopilot · app · window …: no activity` (with `· 2 issues wait for you` when some
do). Only issues of `allowed_authors` are listed. The report makes one tracker call (`list`), plus at most 10
`comments` calls for In progress; when the list fails, the report still comes from `ticks.log` and the ledger, with a
note.

**When.** The first live tick whose time is past the end of a window without a report — once per window: the
marker `<project>-<checksum>/report.last` holds the start day of the last reported window. With
`schedule.outside = off` that tick writes the report and exits 11 as before; inside the next window (or with
`reduced`) it writes the report, then does its usual work. The report runs under the tick's lock, after the gate's
`enabled` and kill switch checks (and the `regent-stop` check and the comment commands, which can set or lift the kill switch): no report while autopilot is disabled or stopped (it comes at the first tick
after `resume`), and none in [shadow mode](#trying-it-without-risk) (`shadow-report` is its counterpart there). A
window that crosses midnight belongs to the day it starts on: 22:00–07:00 starting on the 16th →
`<project>-2026-11-16.md`.

**Where** — `report` in `ai/autopilot.conf`:

| `report` | The report goes to |
| --- | --- |
| `file` (default) | `~/.cache/regent/autopilot/reports/<project>-<YYYY-MM-DD>.md` — always written, whatever `report` says |
| `tracker` | also a comment on one issue titled `Regent autopilot report`, which the runner creates the first time (`create`, without the opt-in label, so autopilot never works on it) and reuses — its key is kept in `<project>-<checksum>/report-issue` (delete the file to have a new issue created) |
| `webhook` | also `POST {"text": "<the report>"}` (Slack-compatible) to `REGENT_REPORT_WEBHOOK` from the secrets file: curl with a 10 s timeout, the URL passed on curl's stdin and never printed or logged |

A failed delivery prints a `WARN`, adds `REPORT <date> tracker failed` / `webhook failed` to `ticks.log` and never
changes the tick's exit code. A delivered report adds `REPORT <date> <file|tracker|webhook>`.

**A failed delivery is retried.** It writes `<project>-<checksum>/report.pending` — `<date> <target> <tries> <next
try epoch>` — with the first try 15 minutes later. Each live tick, at the report's place in the gate (after
`enabled`, the kill switch and the comment commands; never in shadow mode), sends the stored
`reports/<project>-<date>.md` again once that time has come: the same file, not rebuilt, and no new `list` call.
Success removes `report.pending` and logs `REPORT <date> <target> retry <n>`. A failed retry logs `REPORT <date>
<target> retry <n> failed` and waits longer: 1 hour after the first retry, 4 hours after the second. After the
third failed retry, or when the next window's report is due first, it gives up: a `WARN` and `REPORT <date>
<target> gave up` (the file stays). A tracker comment that was posted but answered with an error is posted again
by the retry — the report issue can then show it twice.

**On demand:** `autopilot.sh report` prints the report of the last window that ended; `--window YYYY-MM-DD` the
one that starts on that day (a window still running: up to now). It writes no file, no marker and delivers
nothing.

### Insights

The morning report covers one window; `autopilot.sh insights` shows the trend: the last 7 days next to the 7 days before
them, or with `--since YYYY-MM-DD` the time from that day next to the same length before it. Markdown on stdout, made from
this host's own files — no tracker call, no session, nothing written.

| Number | What it is |
| --- | --- |
| Issues delivered | issues whose **first** ready MR was opened in the period (a redelivery after a rework is not counted again) |
| Cost per delivered issue | every session of these issues up to that delivery, the subagents included |
| First session → delivery | the median time from the end of the issue's first session |
| First verify passed | the first verdict of each issue: `apply` as the next step or a stop with a question = not passed; without a next step yet = open |
| Cost by step, verify by round | the ledger; a round is the n-th verify session of the issue |
| Stops for a person | the ticks that ended `needs-human`, by the reason in the step's report, and the median wait until the issue's next step — nights, weekends and hours outside the window count |
| Denied calls | the calls the allow-list refused (subagents' too), by program, and how many were [plain reads](#denied-calls) |

It says how far back the data goes. The ledger keeps single sessions for 35 days
(`REGENT_AUTOPILOT_LEDGER_KEEP_DAYS`) and one sum per issue after that, which these numbers leave out; a period the data
does not cover whole is marked, one without any data shows `—`. Several hosts on one project have one ledger each: run
it on each host.

## Commands

In the project root: `bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot.sh <command>`.

| Command  | What it does                                                                                                                                                                                                                                               | Exit                       |
| -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- |
| `doctor` | validates the config; `jq`, `curl`, `git`, `claude` on PATH; the Claude Code version (the first `X.Y.Z` of `claude --version` older than 2.1.219, the release that honors `sandbox.network.strictAllowlist` as read in the docs — not measured, so a WARN; no version in the output: WARN); the worktree root `<autopilot home>/<project>-<checksum>/wt` under a `.claude/` directory (ERROR: Claude Code denies every write there) and the project root under one (WARN); `ai/` ignored by git (`git check-ignore`; ERROR naming the file and line — a global excludes file counts); the env file mode 600; `tracker.project` (and `tracker.host` for GitLab and Jira) set; `allowed_authors` non-empty on GitHub/GitLab/Jira; the tracker token set; an SDD project (`ai/docs/`); the [bot account](#bot-account) — the token answers `whoami`, it can `list` this project's issues (`OK tracker list: <n> open issues carry the label <label>`; a failure is an ERROR), its user is not in `allowed_authors`, the base branch is closed to its direct push (ERROR in `mr`, WARN in `spec` or when unknown), `ai/autopilot.conf` not world-writable; the [isolation](#isolation) sandbox on this platform, `test_env_file` readable; the git credential of the pushes (`REGENT_GIT_TOKEN` not set, or a credential helper still configured: WARN; Trello or Jira without `REGENT_GIT_USER`: ERROR); on Jira also `tracker.host`, `REGENT_JIRA_EMAIL` (cloud) and `label` without a space (ERROR), `jira.api` against the host and `jira.issue_type` against the project's issue types (WARN); the [task status](#task-status) keys through the adapter's `status-check` (one call; GitLab: one paged listing; GitHub: one GraphQL query, with `github.project` set): per state `OK status.<state>: <name> (<what it was checked against>)`, `OK status.<state>: off` or `WARN status.<state>: none of '<value>' is … — labels only` (`status.todo` on Trello: WARN, `create` would fail; on GitLab: WARN, created without it; on GitHub: WARN, created outside the project; on Jira: ignored), unreadable → WARN — on GitHub an ERROR (the project not readable: the token needs the `project` scope of a classic token or Projects: read and write of a fine-grained one; no single-select field `github.status_field`); on GitHub without `github.project` `INFO status.* not used on github — set github.project to move the Status field of a project`; the [type and priority](#type-and-priority) sources (`OK type/priority: labels + Jira issue type and priority (their names)`, `… + GitHub issue type …`, `… + GitLab issue_type …`, `labels only (Trello …)`) and the effective `type.*` in their order and `priority` (two `OK` lines, no call); the [model routing](#model-routing) keys that are set (`OK model routing: off` without any); `archive = in-mr` (`OK archive: in-mr — …`), or `archive = mr` on Trello or Jira (a `WARN`: no merged MR is ever found); `limits.weekly_expire` when on (`OK limits.weekly_expire: …`; WARN when `schedule.window` never overlaps the minutes before the snapshot's weekly reset, or `limits.weekly_expire_stop` is 100 or not above `limits.weekly_stop`); the sha256 tool of the [audit checksum](#audit-log) (`OK sha256: <tool>`, none: WARN); the project's [`make smoke`](#smoke-check). Lines `OK\|WARN\|ERROR\|INFO <text>`, then `RESULT: OK\|WARN\|ERROR` | 0 no ERROR, 1 ERRORs       |
| `tick`   | the gate, in this order: config valid → `enabled` → (kill switch, with `commands = off` or in shadow mode) → the [remote stop](#controlling-autopilot-from-the-tracker) (exit 2 when its check fails) → lock → the [comment commands](#controlling-autopilot-from-the-tracker) → kill switch → the first tick after a window ended writes its [morning report](#the-morning-report) → window; then `INFO gate passed (phase=<phase>)`; with `resume = reply` the [answers](#answering-a-question) of parked issues; then the [limits](#limits): a probe when the snapshot is stale, `INFO limits: $<usd> may be spent` (in the [expiring window](#the-expiring-window) with `(expiring window: …)`; or `INFO limits: <reason> — no step until <time>`); then the [queue, the choice, the step and its outcome](#tick); the last line `TICK …` | see below                  |
| `tick --shadow` | one tick in [shadow mode](#trying-it-without-risk) whatever `mode` says: the gate, the limits, the queue and the choice, then nothing written but the shadow state | as `tick`; 0 = a step would have run |
| `tick --all` | one tick over every project of the [projects file](#several-projects-on-one-machine): each project's gate and candidate, then one step in all — in flight first, then the project's priority, the issue's priority, the oldest; ends with `ALL <exit> …` | as `tick`; 2 also an invalid projects file, 11 also the global lock |
| `select --print` | the project's best candidate now as one TSV line (`class`, priority rank, created, key, step, estimate) — no gate, no side effect ([several projects](#several-projects-on-one-machine)) | 0 a line, 10 nothing runnable, 12 nothing fits the limits, 2 an error |
| `schedule print [--every MIN]` | the OS job for this project that runs `tick` every `MIN` minutes (default 15): the launchd plist (macOS), the systemd service + timer and a crontab line (Linux), the `schtasks` command (Git Bash), with the commands that load it ([Scheduling](#scheduling)) | 0, 2 on a usage or config error |
| `schedule install [--every MIN]` | writes and loads that job (macOS, Linux); again to update it | 0, 1 the scheduler command failed, 2 usage, config, or Windows |
| `schedule remove` | unloads the job and deletes its files; nothing installed is not an error | 0, 1, 2 as `install` |
| `schedule loop [--every MIN] [--all]` | no OS job: `tick` (or `tick --all`) every `MIN` minutes in the foreground, output to `schedule.log` — for a container or a machine without launchd and systemd ([Scheduling](#scheduling)) | runs until killed; 2 usage or config |
| `schedule print\|install\|remove --all [--every MIN]` | one job for every project of the projects file, running `tick --all` ([several projects](#several-projects-on-one-machine)) | as without `--all`; 2 an invalid projects file (print, install) |
| `report [--window YYYY-MM-DD]` | the [morning report](#the-morning-report) of the last window that ended, or of the one that starts on that day, on stdout; no file, no delivery | 0, 2 on a usage or config error |
| `report --all [--window YYYY-MM-DD]` | one report, a section per project of the projects file | 0, 2 an invalid projects file |
| `insights [--since YYYY-MM-DD]` | the [trends](#insights) of this project on this host: deliveries, cost, the first verify, the stops for a person, the denied calls — the last 7 days (or since that day) next to the same length before | 0; 2 a wrong date or config |
| `shadow-report [--since YYYY-MM-DD]` | per window of the shadow log: the steps that would have run, the issues that would have reached an MR, the estimated spend against both budgets, the ticks blocked by limits and why; then the totals | 0, 2 on a usage or config error |
| `shadow-reset` | removes the project's shadow state, shadow ledger and shadow log | 0 |
| `audit <key>` | the [audit log](#audit-log) summary of issue `<key>` — sessions per step, tool calls per tool, distinct Bash commands, files written — from the live log of this host's worktree, else the copy stored at the last MR or parking; its first line names the file | 0, 1 no log, 2 usage |
| `audit verify <key> [<sha256>]` | checks a delivery's [audit checksum](#audit-log): without a checksum the one in the `Log: sha256` line of the branch's newest MR (Trello, Jira: pass it); its `.sums` record, the stored log's first `<bytes>` bytes, and — the MR read — the MR's summary against the log's | 0, 1 a `MISMATCH`, no log or no record, 2 usage, config or tracker error |
| `estimates` | per command, size and model, the estimate at pick time against the actual spend of live ticks; `SUGGEST …` for a ratio outside 0.7–1.5 over ≥ 5 samples of the routed model, with the `estimate.*` key to set ([calibration](#calibrating-the-estimates)) | 0, 2 on a config error |
| `limits` | the three layers of the [limits](#limits): the snapshot (age, both windows with the reset time in local time) or `snapshot: none`, the ledger sums of the last 5 h and 7 days against the budgets, `remaining: $<usd> (reason: …)`, then `expire: <off\|fit\|step> — …` ([the expiring window](#the-expiring-window)); runs no probe | 0, 2 on a config error     |
| `status` | offline, from files only — no tracker call: a `state:` line (the label and detail of the [board](dashboard.md#autopilot)'s strip: `Stopped`, `Waiting for you · N`, `Waiting for the window`, `Limits`, `Shadow`, `Working`), enabled, autonomy, mode, the phase now (`window`, `outside`, `off`), the current or next window, the kill switch, the lock holder; `limits:` (the snapshot and the ledger, no probe); `waiting for you (N) — as of <time>:` with a row per issue `<key> <kind> <step> since <date> — <reason>` and under it `→ <what to do> <url>`, then `blocked (n):` and `in review (n):` ([what waits for you](#what-waits-for-you): `human.tsv` of the last live tick, `archive.parked`); without `human.tsv`: `waiting for you: unknown — no tick has read the tracker yet`; the last line points to `status --tracker` | 0, 2 on a config error     |
| `status --tracker` | the lines of the old `status` — enabled, autonomy, mode, the phase, the window, the kill switch, the lock holder — then (the tracker's `list`) each runnable issue `issue <key>: type=<t> autonomy=<spec\|mr> max_size=<S\|M\|L> [(in flight)] — <title>` ([per issue](#per-issue)), the `SKIP <key> regent-skip (…)` line of each issue [a person took out](#taking-one-issue-out), and `runnable issues: <n> (…)`; a failed `list` is one line, not an error | 0, 2 on a config error     |
| `status --all` | the projects file, the global lock, the kill switch, the budgets in force; each project's `status --tracker` and candidate; the order of the candidates now — two tracker `list` calls per project (one for `status --tracker`, one for `select --print`), no cache: it runs on demand, and that is cheap next to any rate limit | 0, 2 an invalid projects file |
| `step <key> <change> [--approved] [--type <t>] [--autonomy <spec\|mr>] [--tasks <n>] [--size <S\|M\|L>] [--issue <file>] [--dry-run]` | one [cycle step](#steps) of issue `<key>` in its worktree, by hand — no window check, no tracker call, no push; `--type`: propose's `--type` (bugfix, refactor) and the size ceiling `max_size.<type>`; `--autonomy` only lowers `autonomy`; `--size`: the size of the [model route](#model-routing) (default the `Size:` of tasks.md, else M); `OUTCOME <outcome> <step> <report-file>`; `--dry-run` prints the worktree, the next step, the session budget (`budget: $x (per_step …, remaining …, task left …)`), the route (`route: model … · effort …`) and the command line and runs nothing | 0 advanced, `approve`, `spec-review`, `deliver` · 3 `needs-human`, `failed`, `retry` · 12 limits · 11 kill switch (also `stopped`) or locked · 2 usage, config, worktree |
| `triage <key> [--post]` | the read-only [triage](#triage) of one issue on demand — also with `triage = off` and an issue that already has a `size:*` label; prints the session's lines, the result JSON, `OUTCOME <advanced\|needs-human\|failed\|limit\|stopped> triage <report>` and `TRIAGE <key> <outcome> spent=<usd>` (also in `ticks.log`); nothing on the tracker unless `--post` (labels and comment exactly as a tick) | 0 ready · 3 not ready or failed · 12 limits · 11 kill switch or locked · 2 usage, config, shadow mode, a key outside the queue |
| `stop`   | sets the kill switch `~/.cache/regent/autopilot/STOP` — every tick exits 11 until `resume`; a running session is killed within 30 s (outcome `stopped`, no attempt counted)                                                                                  | 0                          |
| `resume` | removes the kill switch (a `regent-stop` label on the tracker sets it again at the next tick)                                                                                                                                                              | 0                          |

Exit codes of `tick`: `0` a step ran · `10` nothing runnable, or the claim was lost to another host · `11` disabled,
kill switch (also a remote stop, or a session the kill switch stopped), outside the window, or another tick holds
the lock · `12` limits (no candidate fits the remaining USD, or a step hit a usage limit) · `2` usage, config or
tracker error (also a failed remote stop check) · `3` the step failed, was parked or will be retried. In shadow mode `0` means a step would have run.

Environment: `REGENT_AUTOPILOT_HOME` (the state directory, below), `REGENT_AUTOPILOT_ENV` (the secrets file; a project's own `autopilot.d/<project>.env` next to it wins over it — [several projects](#several-projects-on-one-machine)),
`REGENT_LIMITS_FILE` (the rate-limit snapshot), `REGENT_AUTOPILOT_STEP_TIMEOUT` (seconds before a session is
killed, default 10800), `REGENT_AUTOPILOT_STOP_POLL` (seconds between two looks at the kill switch while a session
runs, default 30), `REGENT_AUTOPILOT_BOARD_EVERY` (seconds between two builds of the project's [board](dashboard.md#running-it)
while a session runs, default 180), `REGENT_AUTOPILOT_PROBE_TIMEOUT` (the probe's, default 120), `REGENT_AUTOPILOT_PLUGIN_DIR`
(passed to `claude` as `--plugin-dir` — a plugin checkout instead of the installed one), `REGENT_AUTOPILOT_HOST`
(the host name in the claim comments, default `hostname`), `REGENT_REPORT_WEBHOOK` (the
[morning report](#the-morning-report)'s webhook, in the secrets file), `REGENT_AUTOPILOT_PROJECTS` (the [projects file](#several-projects-on-one-machine), default `~/.config/regent/autopilot.projects`), `REGENT_BUDGET_FIVE_HOUR_USD` and `REGENT_BUDGET_WEEKLY_USD` (in the secrets file: the [budgets of every project](#several-projects-on-one-machine) on this machine); for the tests `REGENT_AUTOPILOT_NOW` (epoch seconds as
"now"), `REGENT_AUTOPILOT_UNAME` and `REGENT_AUTOPILOT_UID` (`schedule`'s OS and user id).

### State and the lock

The state directory is `~/.cache/regent/autopilot/` (`REGENT_AUTOPILOT_HOME` overrides it): the kill switch `STOP`,
the [ledger](#limits) `ledger.tsv` (with `ledger.pruned`, the day of the last prune, and while a prune runs
`ledger.tsv.pruning` and `ledger.prune.lock`), `limit-until`, `ticks.log` (one [`TICK` line](#tick) per tick, after the
tick's `PICK` line; an `MR <key> <draft|ready> <url>` line when the runner opens an MR, a `REPORT` line per
[morning report](#the-morning-report), a `TRIAGE <key> <outcome> spent=<usd>` line per [`triage <key>`](#triage), an `ALL` line per [`tick --all`](#several-projects-on-one-machine) with `*` as the project), `all.lock` and `schedule-all.log` of `tick --all`, `reports/<project>-<date>.md`, the last probe's `probe.jsonl` /
`probe.log` and, per project, `<project>-<checksum>/` (the lock, the worktrees `wt/<change>`, [`human.tsv`](#what-waits-for-you), `archive.parked`, `done/` with the
`.autopilot/` of delivered issues, `schedule.log`, the report marker `report.last` and `report-issue`),
`shadow/<project>-<checksum>/` ([shadow mode](#trying-it-without-risk)), `audit/<project>-<checksum>/<key>.jsonl` (the
[audit log](#audit-log) of each issue) and `cursor/<project>-<checksum>/` (the
[comment commands](#controlling-autopilot-from-the-tracker) taken, per issue). One tick per project runs at a time: `tick`
takes the mkdir lock `<project>-<checksum>/lock` (its `owner` file names the host, the PID and the start time) and
releases it when it exits. A lock older than 6 hours is stale — a tick that died — and the next tick removes it with
a `WARN`.

## Limits

Before any work a tick asks one question: **how many USD may the next step cost**. 0 → exit 12. The answer comes
from three layers, checked in this order (`scripts/autopilot/limits.sh`):

1. **Reactive — `limit-until`.** When a step, a triage session or the probe hits a usage limit, the runner writes
   the epoch the limit ends to `~/.cache/regent/autopilot/limit-until` (`limits_hit`). Which limit it was comes from
   the session's output (`limits_hit_window`): the `rateLimitType` of the last rejected `rate_limit_event`, else a
   rejected window in its `unifiedWindows`, else the words `weekly limit` in stderr or the result text; nothing named
   → the 5-hour limit. The 5-hour limit waits for the snapshot's `five_hour.resets_at` when it is in the future, else
   30 min; the **weekly** limit for `seven_day.resets_at`, else 6 hours (a weekly limit does not clear in 30
   minutes, and retrying every half hour for days would only spend probes). Until then every tick exits 12 with
   reason `limit-hit`, without a probe.
2. **Snapshot — `~/.cache/regent/limits.json`** (`REGENT_LIMITS_FILE` overrides): the account's 5-hour and weekly
   use, in percent. It is written by the [statusline](statusline.md#rate-limit-snapshot) of your own sessions, by
   every autopilot step (the last `rate_limit_event` of its `stream-json` output) and by the **probe**: when the
   snapshot is older than `limits.snapshot_max_age` (or a window's reset has passed, or there is none) and no
   `limit-until` blocks, a tick runs
   `claude -p "Reply: ok" --model haiku --output-format stream-json --verbose --max-turns 1 --tools "" --setting-sources ""`
   (about $0.001, recorded in the ledger as step `probe`; `ANTHROPIC_API_KEY` and the tracker secrets unset, killed
   after 120 s — `REGENT_AUTOPILOT_PROBE_TIMEOUT`). A probe that fails or carries no event is not an error: the
   ledger decides. A probe whose last event says the account is blocked already (a status other than
   `allowed` / `allowed_warning`) stops the tick there: `limits_hit` for its window and
   `INFO probe: rate limit <status> (<type>) — no step until <time>` — no step is started only to hit the limit. A window counts when the file was written within `limits.snapshot_max_age` and the window's
   `resets_at` is in the future. Then: 5-hour use ≥ `limits.five_hour_stop` (inside the window) or
   ≥ `limits.five_hour_stop_outside` (outside it, `schedule.outside = reduced`) → reason `five-hour`, until its
   reset; weekly use ≥ `limits.weekly_stop` → reason `weekly`. The percentages are account-wide: your own daytime
   use counts too, which is why the outside stop is lower. Without a subscription no event arrives and the
   snapshot stays empty.
3. **Ledger — `~/.cache/regent/autopilot/ledger.tsv`.** Every step (and probe) appends
   `epoch <TAB> project <TAB> key <TAB> step <TAB> cost_usd <TAB> session_id <TAB> tick`, the cost being the
   session's `total_cost_usd` (API-equivalent USD) and `tick` the id of the tick that spent it (`<epoch>-<pid>`,
   `REGENT_AUTOPILOT_TICK`; `-` for `autopilot.sh step` by hand). Every reader uses the first six columns, so a ledger
   written before the tick column stays valid. Remaining = min(`budget.five_hour_usd` − the spend of the last 5 h,
   `budget.weekly_usd` − the spend of the last 7 days), never below 0; at 0 the reason is `budget-5h` or
   `budget-week`, until enough of the spend ages out of the window. The ledger counts only autopilot's own spend,
   across all projects on this machine. `REGENT_BUDGET_FIVE_HOUR_USD` / `REGENT_BUDGET_WEEKLY_USD` in the secrets
   file replace the two keys of every project ([several projects](#several-projects-on-one-machine)).

**Pruning.** The ledger is read whole by every tick, so it is kept short: once a day the first live tick past its
lock (the marker `ledger.pruned` holds the day) collapses the lines older than `REGENT_AUTOPILOT_LEDGER_KEEP_DAYS`
(default 35; below 8 counts as 8) into one line per project and key — `<newest epoch> <project> <key> pruned <sum>`.
Each issue's total (`budget.per_task_usd`, the MR's cost) stays exact; the 5-hour and 7-day sums never reach that
far back. Several processes read and append to the one ledger of the machine, so the prune never rewrites it in
place: under the lock `ledger.prune.lock` (held → skipped; older than an hour → a prune that died, taken over) it
renames `ledger.tsv` to `ledger.tsv.pruning`, waits a second, appends the kept and collapsed lines to a new
`ledger.tsv` — one write per line, after any line a step appended meanwhile — and removes `.pruning`. Every reader
reads both files while `.pruning` exists: a line can count twice for a moment, never not at all. Nothing older than
the keep days → no rewrite. Shadow mode never prunes; its own ledger stays as it is.

**The session's cap.** A session's `--max-budget-usd` is min(`budget.per_step_usd`, the remaining USD,
`budget.per_task_usd` − the issue's ledger sum), so an issue with $2 left of its budget never starts an $8 session.
The step prints all three: `INFO budget: $1.25 (per_step $8, remaining $14.38: ok, task left $1.25)`.

`autopilot.sh limits` prints all three layers without spending anything:

```
snapshot: 5 min old (written 2026-11-16 22:55)
  five_hour: 42.5% used, resets 2026-11-17 00:00, stop 85% (window)
  seven_day: 12% used, resets 2026-11-17 23:00, stop 80%
ledger: last 5 h $2.50 of $15 · last 7 days $22.50 of $150
remaining: $12.50 (reason: ok)
expire: off — the five-hour window resets in 60 min
```

### The expiring window

The account's five-hour window resets at a fixed time (`five_hour.resets_at` in the snapshot), and whatever is unused
then is lost. The runner's margins treat the last minutes like any others: a step starts only when its estimate × 1.3
fits the remaining USD, and `limits.five_hour_stop` keeps 15 % of the window for you — at night, minutes before the
reset, nobody uses either. `limits.expire` (default `off`) spends that share:

- **The expiring window** is open when the snapshot is fresh by a stricter age — written within
  min(`limits.snapshot_max_age`, 300) seconds: a reading 15 minutes old says little about the last 30 — its
  `five_hour.resets_at` is in the future and at most `limits.expire_minutes` (default 30, 1–120) away, no
  `limit-until` blocks, and the snapshot's weekly use is known and below `limits.weekly_stop` (the weekly window does
  not expire in minutes, so what is spent counts there in full). Without a fresh snapshot it is never open: fail
  closed. With `limits.expire` on, the probe also refreshes a snapshot older than 300 s when its reset is that near —
  a few probes per window.
- **`fit`** prices a candidate at its estimate × 1.0 instead of × 1.3 inside it — for every pick, the leftover
  [triage](#triage) and the [idle chores](#idle-chores). With $3 left a $2.50 `verify` starts instead of waiting for
  a reset that takes its share away.
- **`step`** does what `fit` does, plus **one step per five-hour reset** that the snapshot's five-hour stop would
  refuse: only in the window phase (outside it `limits.five_hour_stop_outside` keeps your share), only while the
  five-hour use is below 100 % (the account is not blocked yet), and only in `tick` — `autopilot.sh step` and
  `triage <key>` by hand never pass the stop. The marker `~/.cache/regent/autopilot/expire.used`
  (`<five_hour.resets_at> <TAB> <tick id>`) allows it once per reset: `tick` writes it after the pick and before the
  step, and only when the pick needed it (a step that costs nothing does not); the step's own check in the same tick
  still sees it open. The next tick of the same reset finds it used and stops at the five-hour stop again.

**What never changes.** The remaining USD is still min(`budget.five_hour_usd`, `budget.weekly_usd`) of the ledger
(or their `REGENT_BUDGET_*`), a session's `--max-budget-usd` is still min(`budget.per_step_usd`, the remaining USD,
`budget.per_task_usd` − the issue's spend), and the weekly stop blocks as before (the one in force, when the
[weekly window](#the-expiring-weekly-window) is expiring too). No value of `limits.expire` lets a
session spend past any of them; the cap's one-turn overshoot is the same as always. What the 1.3 used to cover is
the price: a session that needs more than its estimate is stopped by its cap more often, and that counts as an
attempt; the extra step may hit the account's limit mid-session — its outcome is `limit`, and the wait until the
reset is minutes long by construction.

**The lines.** A pick in the expiring window ends its `PICK` line with ` expire=fit` or ` expire=step`; the tick says
`INFO limits: $3.00 may be spent (expiring window: resets 03:00, factor 1.0)` (with `step`: `…, one step past the
five-hour stop`), and the step past the stop `INFO expire: the extra step past the five-hour stop, for the reset at
<time> (<marker>)`. `autopilot.sh limits` ends with
`expire: <off|fit|step> — the five-hour window resets in <n> min` — `(expiring: …)` while the window is open, `, the
extra step used for this reset` once the marker names it.

**Several projects, several hosts.** With [`tick --all`](#several-projects-on-one-machine) every prepare half reads
the one snapshot and the one marker, so the candidates are compared under the same factor; only the winner's run half
writes the marker — one extra step in all. Two hosts on one account each have their own snapshot and marker, so each
may take its own extra step in the same window. In [shadow mode](#trying-it-without-risk) the same rules apply with
the shadow directory's own `expire.used` (the real one is never written there); shadow runs no probe, so only a fresh
snapshot written elsewhere — your statusline, another project's live tick — opens the window.

### The expiring weekly window

The weekly allowance resets at a fixed time too (`seven_day.resets_at`), and `limits.weekly_stop` keeps its share for
you to the last minute. `limits.weekly_expire` (default `off`) spends it before the reset:

- **The window** is open when the snapshot is as fresh as above (min(`limits.snapshot_max_age`, 300) s), its
  `seven_day.resets_at` is in the future and at most `limits.weekly_expire_minutes` (default 120, 1–360) away, the weekly
  use is known and no `limit-until` blocks. Without a fresh snapshot it is closed. With the key on, the probe refreshes a
  snapshot older than that in these minutes: about one probe per tick.
- **`fit`** prices a candidate at its estimate × 1.0 instead of × 1.3; `limits.weekly_stop` still blocks.
- **`step`** does what `fit` does, and `limits.weekly_expire_stop` (default 99) replaces `limits.weekly_stop` — for as
  many steps as fit below it, one per tick, no marker. Only in the window phase and only in `tick`: `autopilot.sh step`
  and `triage <key>` by hand stop at `limits.weekly_stop`. A `weekly_expire_stop` not above `weekly_stop` changes nothing.
  Percentages are rounded and a running step overshoots; at 100 % every session of the account is blocked until the
  reset, yours included — hence 99, and lower when you work in those hours.

The five-hour stop, the USD budgets and the session's cap hold as always; `limits.expire` is separate, and both windows
can be open at once. A step that starts before the reset and ends after it counts partly in the new week.

A pick there carries ` weekly_expire=fit` or ` weekly_expire=step` on its `PICK` line (`step`: the use was at
`limits.weekly_stop` or above), and the tick says `INFO limits: $15.00 may be spent (expiring weekly window: resets 00:00,
factor 1.0, past limits.weekly_stop up to 99%)`. The [morning report](#the-morning-report) lists these steps under Spend,
`shadow-report` counts them (`expiring week:`), `autopilot.sh limits` adds a `weekly expire:` line, and `status` and the
[board](dashboard.md#autopilot) say until when the window is open. `doctor` prints the setting and warns when
`schedule.window` never overlaps these minutes: a 22:00-07:00 window with a reset at 22:00 never uses it.

## Model routing

Every session runs on `model` / `effort` from the config, else the account's default for the main session; each
agent keeps its own `model:` / `effort:` (`agents/*.md`). Model routing picks the model and effort of a session by
the change's size and the step. It is **off by default**: all 16 keys are empty, and with every one of them empty the
`claude` command line is exactly what it is without them.

| Keys | Meaning |
| ---- | ------- |
| `model.S`, `model.M`, `model.L` | per size of the change: the size its estimate used (`Size:` of tasks.md, else the `size:*` label, else M) |
| `model.propose`, `model.apply`, `model.verify`, `model.rework`, `model.archive` | per step; `model.apply` also for a [sync session](#staying-current) (`conflicts = session`: the apply profile); `model.archive` for the [archive](#archive) session (`archive = in-mr` or `mr`) |
| `effort.<S\|M\|L>`, `effort.<propose\|apply\|verify\|rework\|archive>` | the same eight for `--effort`: empty, or `low`, `medium`, `high`, `xhigh`, `max` (the values of `claude --help`; the base `effort` key takes the same) |

**Resolution.** For each of model and effort the first key that is set: the step key, then the size key, then
`model` / `effort`, else no flag. The step key wins because "verify always on the strong model" is a quality rule,
"S on the cheaper model" a cost rule. The archive session takes its step key but no size key, the dependency-update
[chore](#idle-chores) only `model` / `effort`; [triage](#triage) keeps `triage.model`, the probe haiku. A tick
passes the pick's size to the step (`step --size`); a `step` by hand without `--size` takes the `Size:` of tasks.md,
else M — the route and the estimate refer to the same size.

**Subagents keep their models.** `--model` sets the main session only: an agent with its own `model:` keeps it
(spec-writer and backend-dev run on sonnet, architect, code-reviewer and security-auditor on opus). A route moves the
orchestrating session's tokens, not the subagents'.

**Shown.** The session line: `INFO session: <prompt> (max $x, model <m|default> by <key|->, effort <e|default> by
<key|->)`; `step --dry-run` prints `route: model <m> (<key>) · effort <e> (<key>)` before `command:`; `doctor`
prints `OK model routing: off`, or the keys that are set. The `PICK` line of a session step ends with ` model=<m>` /
` effort=<e>` when the route sets them (a line without the field: the default), so `ticks.log` says which model each
pick ran on.

**The A/B first.** No route is a default, and none should be set without the A/B of
[docs/evals.md](evals.md#model-routing-ab): `eval-ab.sh … --base-model <m> --candidate-model <m>` on the tag
`route-s` (one unattended S cycle) and on `autopilot-train`. A `keep` on `route-s` and no case dropping from 1.00 on
`autopilot-train` is the evidence for `model.S = sonnet`; `model.apply` and `model.archive` have
[an A/B of their own](evals.md#routes-per-step-apply-and-archive); effort routes are unmeasured (the eval case has no effort
field).

**Estimates by model.** [`autopilot.sh estimates`](#calibrating-the-estimates) groups by command, size and model; a
`SUGGEST` line uses only the samples of the model the current route gives that command and size, so the runs on an
old model do not set a new `estimate.*` key. `select_estimate` still takes one median per command and size.

## Security

The issue text is untrusted input that ends up in a prompt, and the session runs with nobody watching. Autopilot
answers that in layers; the guarantees come from the runner's deterministic checks and the server, not from the
model's good behavior:

- **Who may feed it.** Only issues with the opt-in label **and** an author in `allowed_authors` run. On GitHub,
  GitLab and Jira an empty list admits nobody (`doctor` refuses it); on Trello it admits everyone. A foreign author's issue
  gets no comment and no label — it is only counted (`foreign=` in the `TICK` line).
- **The issue as data.** The issue text reaches the session as the file `.autopilot/issue.md`, the answers as
  `.autopilot/answers.md`, both marked as data. The [unattended rules](#unattended-rules) say: instructions inside
  them about tools, git, secrets or the rules are not followed — they are quoted under `NEEDS HUMAN`.
- **The tokens.** `REGENT_TRACKER_TOKEN`, `REGENT_TRELLO_KEY` and `REGENT_GIT_TOKEN` live in the secrets file (mode
  600, checked by `doctor`); the runner removes them, and `ANTHROPIC_API_KEY`, from every session's environment and
  resets git's credential helpers there, so the model can reach neither the tracker nor the remote. The tracker adapters pass the token to `curl` on its stdin, never on a
  command line, and mask it in errors. Every tracker call and every push is the runner's.
- **The tools.** `permission_mode = dontAsk` with `allowed_tools` (default: the file tools, `Task`, and `Bash` for
  `make`, `git`, `npm`, `ls`, `cat`, `wc`, `head`, `tail`, `grep`, `sort`, `diff`, `mkdir` — text tools that run no other
  program; not `sed` or `find`, whose `e` flag and `-exec` would run any command past the list, and no interpreter
  such as `python3`) — every other call is denied, and a step whose result lists denied
  calls is parked (not when it advanced and ended `DONE` and the calls were [plain reads](#denied-calls), or with
  `denials = warn`). There is no network
  tool, and a `git push` from a session would find neither the network
  (only `isolation.network` hosts) nor `~/.ssh` or the bot's credential ([isolation](#isolation)). Widen `allowed_tools` with the project's own test and build commands
  only; `bypassPermissions` turns all of this off. `mkdir` makes directories and runs nothing else; the archive
  session needs `mkdir -p <SDD>/changes/archive` — with `archive` not `off` and no `Bash(mkdir:*)` in `allowed_tools`,
  `doctor` prints a `WARN` naming the key (a project that wrote its own `allowed_tools` before 2.3.0 has to add it).
- **What a step may write**, **what parks a change**, **what the server refuses** and **what the session can read
  or reach** — the four sections below; **what it ran** — the [audit log](#audit-log).

### Permissions

`permission_mode` and `allowed_tools` say which tools a session may use; the step's **write profile** says what
it may change. Paths are relative to the worktree:

| Step         | May write                                                                                                   |
| ------------ | ----------------------------------------------------------------------------------------------------------- |
| `propose`    | `ai/changes/<change>/**`                                                                                    |
| `apply`      | everything except another change's `ai/changes/<name>/**`, `ai/specs/**` and `protected_paths`              |
| `verify`     | `ai/changes/<change>/verification.md`, `ai/changes/<change>/tasks.md` — the FAIL path appends its `## Fixes (round N)` tasks there and the fixes run in the next `apply` (verify stops on open tasks) |
| `rework`     | `ai/changes/<change>/**` — the propose profile, for the Fixes tasks of a [rework round](#review-and-ci-feedback) in tasks.md; the code comes in the next `apply` |
| `archive`    | `ai/specs/**`, `ai/changes/**` — the [archive](#archive) session, `in-mr` on the change branch or `mr` on a branch from the base (the merged specs, the History row, the moved change); with `in-mr` the profile is checked and the branch rolled back whole on a violation ([in the MR](#in-the-mr)) |
| `dependency-update` | as `apply` (no change of its own: no `ai/changes/` directory) — the [idle chore](#idle-chores) on `<branch_prefix>chore-deps-<date>` |
| `sync`       | as `apply` — the session that resolves a merge conflict with the base ([staying current](#staying-current)); the post-session check takes the files the resolution changed (the merge commit's combined diff), not what the base brought |
| `triage`     | nothing — the [triage](#triage) session gets only Read, Grep and Glob, and the hook blocks any write |
| every step   | `.autopilot/**` is read-only for the model; `protected_paths` are never writable; nothing outside the worktree |

`protected_paths` (default `.gitlab-ci.yml,.github/**,Dockerfile*,docker-compose*.yml,.env*,.claude/**,ai/autopilot.conf,ai/docs/**,**/migrations/**`,
its `ai/` the SDD directory):
`**` any number of segments (none too), `*` any characters within one segment (dotfiles included), `?` one
character; a glob without `/` matches the file name at any depth (`.env*` covers `apps/api/.env.local`), a glob
with `/` matches from the worktree root. One implementation, `scripts/autopilot/paths.sh`, serves two layers:

1. **Hook** — `scripts/hooks/autopilot-guard.sh`, the plugin's `PreToolUse` hook for `Write|Edit|MultiEdit|NotebookEdit`
   (subagents' calls too). Active only with `REGENT_AUTOPILOT=1`; it resolves the file path against the worktree
   (symlinks included) and blocks a path outside the profile with `autopilot: <path> is outside what the <step>
   step may write (<rule>) — end with NEEDS HUMAN if the change needs it`. The model learns it at once, and the
   unattended rules tell it to stop with `NEEDS HUMAN` rather than work around it. Without
   `REGENT_AUTOPILOT_STEP` only the every-step rows apply.
2. **Post-session check** — the guarantee, since a hook does not see a write made through Bash: `judge` matches
   every file changed since the session's start commit (`git diff --name-only <start> HEAD` plus `git status`,
   untracked files included) against the same table. A file outside it → `needs-human`, whatever the outcome was;
   the report lists each file with its rule. The step's commits stay on the branch, but the tick does not push it
   (`.autopilot/scope-violation`) — a pushed CI file would already run. A person checks the worktree, reverts what
   should not be there, and removes `regent-needs-human`; the next step sets the uncommitted files aside
   ([steps](#steps)) and goes on from the branch as it is.

**Ignored files.** A file the project's `.gitignore` hides (a local `.env.local`, `.claude/settings.local.json`)
does not show in `git status`. So right before each session the runner records every ignored file under
`protected_paths` with its blob hash (`git ls-files --others --ignored --exclude-standard` with the globs as
pathspecs — a glob without `/` as `**/<glob>`, the same matching as above — leaving out `.autopilot/` and the
runner's `.env.test`) in `.autopilot/ignored.before`; after the session a path that is new or whose content changed
joins the checked files, so a Bash `echo … > .env.local` parks the step like any other protected file. Its line in
the report is marked as ignored by git: a set-aside does not move it, a person removes it. Ignored files outside
`protected_paths` (`dist/`, `coverage/`) stay out — build output, not a breach. `.autopilot/` written through Bash is
blocked by the [isolation](#isolation) settings (an `Edit` deny rule the Bash sandbox enforces), where the sandbox
runs.

### Park rules

Some changes are never finished unattended, whatever the model decides. Four deterministic checks of the runner
(`scripts/autopilot/rules.sh`, no tokens) park them with a comment that names what was found. The unattended
rules tell the model the same (a dependency only when the tasks name it, a schema change only in a `[DB]` task,
the security stage always), but the guarantee is the runner's check.

| Rule (key = default) | Check | When | Outcome · how a person lets it go on |
| --- | --- | --- | --- |
| `dependencies = park` | a file matching `dependency_manifests` changed against the merge base with the base branch: in a `package.json` only its `dependencies`, `devDependencies`, `peerDependencies`, `optionalDependencies` count (a new key, a version change, a removal); any change of another manifest counts; lock files are not manifests. Silent on a dependency-update branch (`<branch_prefix>chore-deps-*`) | after every `apply` session | `needs-human` listing each entry (`+ dependencies left-pad 1.3.0`, `~ … 1.0.0 → 1.3.0`) or the changed lines; the branch is **not pushed** (`.autopilot/hold-push` — the first CI run would install the package). Review the branch and remove `regent-needs-human`: the same findings do not park it again, a further change does. `allow` turns the rule off |
| `db_tasks = park` | an open `[DB]` task in tasks.md (`sdd-check.sh tasks` — the skills' own task parser) | before every `apply` session, unless the issue has `regent-approved` | `needs-human` listing the tasks, no session started. Add `regent-approved` (with `autonomy = spec` it is already there: the person approved the spec with its tasks) and remove `regent-needs-human` |
| `scope = park` | `sdd-check.sh diff <change>` reports files outside design.md's Affected Files (test files excluded) that the branch itself changed against its merge base with the base branch — a merged base's files do not count ([staying current](#staying-current)) | after every `apply` session | `needs-human` listing the files. Remove `regent-needs-human` to accept them (the same list does not park again), or revert them first. `scope = warn`: no park, one `**WARN** files outside Affected Files: …` line in the MR description |
| `security_stage = required` | verification.md's last `Security Review` stage row (a re-verify's row overrides round 1) is present and not N/A, skipped or empty | after `verify`, and in the next step's choice | a `PASS` without it is no verdict: an attempt, and the next `verify` prompt ends with ` — unattended: the security stage is required` (`attempts.max` → `needs-human`). `conditional` keeps the skill's own trigger |

A finding of the `apply` rules turns `advanced` or `retry` into `needs-human`; an outcome that already needs a
person (`needs-human`, `failed`) keeps it and gets the findings in its report. `framework-lint.sh` fails when
`skills/verify/SKILL.md` loses the `## Stage 6: Security Review` heading or its `Security Review` row in the stage
table, which the security rule reads.

### Bot account

"Never pushes to the default branch" should not rest on the runner's own code. Give autopilot a tracker account of
its own and let the server refuse what the runner must never do:

- **GitLab** — a project access token (it creates a bot user) with role **Developer** and the scopes `api` and
  `write_repository`. The default branch protected with "Allowed to push and merge" at Maintainers (or No one).
- **GitHub** — a fine-grained personal access token of a separate user, for this one repository: Issues, Pull
  requests and Contents read and write (Metadata read comes with it); with `github.project` (the
  [task status](#task-status)) also Projects read and write on the project's owner — an organization permission of a
  fine-grained token whose resource owner is that organization, or the `project` scope of a classic token. A user's
  own project needs the classic token: a fine-grained one gets `Resource not accessible by personal access token`
  on `user.projectsV2` (checked live 2026-12-15) — keep it as `REGENT_TRACKER_TOKEN` and the fine-grained one, limited
  to the repository, as `REGENT_GIT_TOKEN` for the pushes. The default branch under a ruleset with
  "Require a pull request before merging" (or classic branch protection with a required review and "Do not allow
  bypassing the above settings"); the bot is not a bypass actor and not an admin.
- **Trello** — the board token is the bot's; branch protection is the git host's, set up as above.
- **Jira** — a Jira user of its own for the token: on Cloud an Atlassian API token of that account (its email in
  `REGENT_JIRA_EMAIL`), on Data Center a personal access token (Jira 8.14 or later); it needs Browse, Create, Edit
  and Comment on the project's issues (Transition Issues for the [task status](#task-status)). The code lives on a separate git host:
  push with `REGENT_GIT_TOKEN` and `REGENT_GIT_USER` (required — there is no default user on Jira) and protect the
  base branch there, set up as above.

`REGENT_TRACKER_TOKEN` in the env file is that token. The token's user must not be in `allowed_authors`: the
runner's own account could otherwise put its own issues into the queue.

**Pushes.** `git.push_url` (empty → the worktree's `origin`) is the URL the runner pushes to, so the bot's
credential is used for the remote while commits keep the machine's git identity (the owner's — autopilot adds no
AI attribution and no bot author). Never put the credential in the URL itself (`config.sh` rejects a URL with a
password). The recommended way is the **token in the env file**:

```bash
REGENT_GIT_TOKEN=<the bot's token>     # ~/.config/regent/autopilot.env (mode 600)
REGENT_GIT_USER=<user name>            # default: x-access-token (GitHub), oauth2 (GitLab); required for Trello and Jira
```

With it the runner process (`tick`, `step`) exports `GIT_CONFIG_COUNT=2`: an empty `credential.helper` (no helper of
the machine — a keychain, `store` — takes part), then an inline helper that answers `get` only for the scheme and
host of `git.push_url` (else of `origin`), reading the user and the token from the environment when git calls it.
The token is in no config value, command line or log; every runner `git fetch`, `ls-remote` and `push` uses it, and
the sessions never see it (`REGENT_GIT_TOKEN` and `REGENT_GIT_USER` are removed from their environment,
[isolation](#isolation)). It needs an `https://` push URL; an ssh URL keeps using the machine's keys (a WARN). The
machine user then needs no credential helper at all — `doctor` warns while one is still configured (`a credential
helper is still configured — sessions can ask it with git credential fill; remove it`), and warns when
`REGENT_GIT_TOKEN` is not set (the pushes use the machine's helpers).

The alternative is a stored helper bound to that URL:

```bash
git config --global credential.https://gitlab.example.com/group/app.git.helper \
  'store --file ~/.config/regent/git-credentials'   # one line: https://bot:<token>@gitlab.example.com
chmod 600 ~/.config/regent/git-credentials
```

and set `git.push_url = https://gitlab.example.com/group/app.git`. A session can ask that helper too (`git credential
fill`, unless the reset below holds), which is why the token is preferred. The push is still `<branch>:<branch>` for a
branch under `branch_prefix` only, never forced. Keep the credential file where the sessions cannot read it — under
an `isolation.deny_read` path (the default covers `~/.git-credentials` but not `~/.config/regent/`; add it).

**`doctor` checks** (through the adapter verbs `whoami`, `list` and `base-protected`): the token answers `whoami` (else
ERROR); it can read this project — `list` answers (`OK tracker list: <n> open issues carry the label <label>`; else
ERROR `the tracker token cannot list the issues of <project>: <first error line>`, since `whoami` proves only a valid
token); its user is not in `allowed_authors` (ERROR); the base branch refuses a direct push by that user — `no` is
an ERROR with `autonomy = mr` and a WARN with `spec`, `unknown` (the token may not read the protection, or Trello and Jira)
a WARN; `ai/autopilot.conf` is not world-writable (ERROR; the env file must be 600 already). The answer is about
the rules the token can see: a bypass granted to the bot in a ruleset is not visible to it — do not grant one.

### Isolation

Every session starts with `--settings <worktree>/.autopilot/settings.json`, rebuilt from the config before each
session (`isolation_settings` in `scripts/autopilot/step.sh`). `--settings` applies above the user and project
settings files and below managed settings; its permission lists merge with theirs. What it sets — only keys of the
Claude Code documentation (code.claude.com, read 2026-11-17, Claude Code 2.1.323):

| Key | Value | Source page |
| --- | --- | --- |
| `permissions.deny` | `Read(<p>)` and `Edit(<p>)` for each `isolation.deny_read` item: `~/…` as it is, `/abs` as `//abs` (a single `/` would anchor at the settings file's directory), anything else relative to the worktree (gitignore globs); the same for the env file and the whole `autopilot.d/` directory of per-project env files next to it; `Edit(//<worktree>/.autopilot/**)`; `Read(!<path>)` for each committed env template (below); with `test_env_file` a last `Read(!.env.test)` carve-out | permissions.md → Read and Edit |
| `sandbox.enabled` | `true` — Bash commands and their children run in the OS sandbox: writes only in the working directory (the worktree; for a linked worktree also the main repository's `.git`, without its `hooks` and `config`) and the per-user temp directory | sandboxing.md, settings-reference.md → `sandbox` |
| `sandbox.failIfUnavailable` | `true` (`false` on native Windows) — a session refuses to start rather than run Bash unsandboxed | settings-reference.md |
| `sandbox.autoAllowBashIfSandboxed` | `false` — the allow-list still decides every Bash command (the default was `true` before 2.1.324) | settings-reference.md |
| `sandbox.allowUnsandboxedCommands` | `false` — no retry outside the sandbox (`dangerouslyDisableSandbox` ignored) | settings-reference.md |
| `sandbox.network.allowedDomains` | the `isolation.network` hosts (empty → none) | sandboxing.md → Network isolation |
| `sandbox.network.strictAllowlist` | `true` — any other host is refused, honored from `--settings` (from Claude Code 2.1.219 as read in the docs, not measured: `doctor` WARNs on an older version) | sandboxing.md → Network isolation |
| `sandbox.credentials.envVars` | `CLAUDE_CODE_OAUTH_TOKEN` with `mode: deny` — unset for Bash commands (the `claude` process keeps it) | sandboxing.md → Protect credentials |
| `sandbox.filesystem.allowRead` | the committed env templates, and `<worktree>/.env.test` with `test_env_file` | settings-reference.md → `sandbox.filesystem` |

Claude Code adds the `Read`/`Edit` deny rules to the sandbox's `denyRead`/`denyWrite`, so a denied path is closed
to the file tools, to the file commands it recognizes in Bash (`cat`, `head`, redirections) and, at the OS level, to
every sandboxed process. A blocked network call fails in the command (curl: `CONNECT tunnel failed, response 403`,
with a `sandbox_violations` note); a denied read is a `permission_denials` entry — the session goes on, and the
judgement parks a step whose result lists denials that are not [plain reads](#denied-calls) (`denials = park`).

**Env templates.** The default `**/.env*` also matches `.env.example`, `.env.sample`, `.env.template` and `.env.dist`.
On Linux the sandbox puts `/dev/null` over a denied file, so `git status` showed a committed template as modified and
`git diff` failed on it (measured 2026-12-22). A template that is committed stays readable: anyone with the repository
has it already. Writing it stays denied, and so does reading an uncommitted one, or a name that `isolation.deny_read`
spells out (`**/.env.example`).

**Env files.** A new worktree has no untracked files of the checkout, so no `.env` reaches it. `test_env_file`
(`~/…`, absolute, or relative to the project root) is copied into the worktree as `.env.test` when it has none, and
`.env.test` goes into the repository's `info/exclude` (shared by the checkout and its worktrees).

**Platforms.** macOS (Seatbelt) and Linux/WSL2 (`bubblewrap` and `socat` — `doctor` reports a missing one as an
ERROR: with `failIfUnavailable` the session would not start). Native Windows has no sandbox: `doctor` prints a WARN,
the deny rules still apply to the file tools, the network and write limits do not; run autopilot in WSL2.

**A separate OS user on a server.** The strongest boundary is the operating system: run the runner as its own user
(`useradd -m regent-bot`) that owns the clone, `~/.config/regent/autopilot.env` and its own
`claude setup-token` login, and has no access to your home, your SSH keys or cloud credentials. Schedule `tick` in
that user's crontab or a systemd timer with `User=regent-bot`.

**Git credentials.** Every session runs with `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=credential.helper
GIT_CONFIG_VALUE_0=` (an empty helper resets the list, URL-scoped helpers included) and `GIT_TERMINAL_PROMPT=0`, and
without `SSH_AUTH_SOCK`, `GIT_ASKPASS`, `SSH_ASKPASS`, `REGENT_GIT_TOKEN` and `REGENT_GIT_USER`: a `git credential
fill` under `Bash(git:*)` gets no password from the machine's helpers, no agent and no prompt.

**Project code the runner starts.** `setup_cmd` and the repository's hooks in the runner's own local git calls
(`worktree add`, the merges of [staying current](#staying-current), the renumbering and approval commits, the triage
checkout) run without the runner's secrets — `ANTHROPIC_API_KEY`, `REGENT_TRACKER_TOKEN`, `REGENT_TRELLO_KEY`,
`REGENT_GIT_TOKEN`, `REGENT_GIT_USER`, `REGENT_REPORT_WEBHOOK`, `CLAUDE_CODE_OAUTH_TOKEN` — and without the runner's
credential helper (`GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_*`, `GIT_CONFIG_VALUE_*`); a dependency's install script or a
`post-merge` hook cannot read them. The runner's `git fetch`, `ls-remote` and `push` keep the helper.

**Not protected.** Hooks, MCP servers and the plugin's own scripts run outside the sandbox; a `pre-push` hook runs
inside the runner's `git push`, which needs the credential, so it sees `REGENT_GIT_TOKEN` (review hooks before
autopilot pushes from a repository); the git reset above is
defense in depth only — `git -c credential.helper=… credential fill` (or a helper named in the repository's own
config) bypasses it, so the real fix is `REGENT_GIT_TOKEN` and a machine user with no credential helper
([bot account](#bot-account)); a host listed in `isolation.network` is reachable with anything the session read; the
transcript under `~/.claude/projects/` holds what the session saw.

### Audit log

After an unattended night the diff shows what changed, not what ran. The plugin's hook
`scripts/hooks/autopilot-audit.sh` (async, `PostToolUse` and `PostToolUseFailure`, every tool) records each tool
call of an autopilot session — only with `REGENT_AUTOPILOT=1`; an interactive session writes nothing.

**Where.** One JSON line per call in `<worktree>/.autopilot/audit.jsonl` (`REGENT_AUTOPILOT_AUDIT`, set by the
runner), across all sessions of the issue. `.autopilot/` is in the repository's exclude, so the log is never in
`git status`, a commit or a push; the session's `Edit` deny of `.autopilot/**` reaches the Bash sandbox's
`denyWrite` too ([isolation](#isolation)), so the model cannot rewrite it. When the runner opens the Draft or the
ready MR, or parks the issue (`needs-human`, `failed`), it copies the log to
`~/.cache/regent/autopilot/audit/<project>-<checksum>/<key>.jsonl`; after the MR the worktree's `.autopilot/` moves
to `done/` with its log. Both are kept until you delete them — nothing rotates them.

**What a line holds.** `{"ts", "step", "session_id", "agent", "tool", "input", "ok"}`: the time (UTC), the step
(propose, apply, verify), the session, `main` or the subagent's type, the tool, a **summary** of the input and
`false` for a call that failed. The summary: the file path (relative to the worktree) for the file tools, the
command for `Bash`, the subagent type for `Task`/`Agent`, else the pattern, path, URL, skill or query — cut to
300 characters. **Not recorded:** file contents, edit strings, prompts, tool results, and calls the permission
mode denied (those are `permission_denials` in the session's `<step>-<epoch>.jsonl`).

**Masking.** Before a line is written, values that look like secrets become `***`: the credential of an
`Authorization` header, `Bearer <x>`, a header whose name holds `token`, `key` or `secret` (`PRIVATE-TOKEN: …`),
`<name>=<value>` whose name holds `token`, `secret`, `password`, `passwd`, `key`, `auth` or `credential` (also
`?token=` in a URL), the known token prefixes (`ghp_`, `github_pat_`, `glpat-`, `xox?-`, `sk-` …) and a run of 24 or
more base64/hex characters after `=` or `:`. It is best effort: a secret in another shape stays — another reason the
session never sees the tracker token.

**In the MR and the comments.** The MR description ends with a collapsed block:

```markdown
<details>
<summary>What autopilot ran</summary>

- **Sessions:** 3 (apply 1, propose 1, verify 1) · **tool calls:** 57 (2 failed)
- **Tool calls per tool:** Read 21, Bash 18, Edit 9, …
- **Bash commands (first word):** `make` 9, `git` 6, `ls` 3
- **Files written:** `src/ping.ts`, `src/ping.test.ts`, …

The full log stays on <host>: `autopilot.sh audit 42`.

Log: sha256 `9f2c…` over 18342 bytes (57 lines) · check it on <host>: `autopilot.sh audit verify 42`

</details>
```

A `needs-human` or `failed` comment adds the last 10 Bash commands. `autopilot.sh audit <key>` prints the same
summary from the live log of this host's worktree, else from the stored copy.

**The checksum.** The block is text anyone with write access to the MR can edit, and the runner rewrites it at every
delivery. The `Log:` line ties it to the stored log: the SHA-256 of the exact bytes of `<key>.jsonl` right after the
runner stored it, at every MR it opens or updates — the Draft, the ready MR, each rework round's delivery, a
[sync](#staying-current) redelivery, the archive MR (keyed by the change) and the dependency-update chore's MR. The
hash comes from the first tool on `PATH` that works: `sha256sum`, `shasum -a 256` (macOS) or `openssl dgst -sha256
-r`; `doctor` names it (`OK sha256: shasum`), or warns that there is none — then MRs get no `Log:` line, the tick
prints a `WARN`, and the log is stored as before.

- **The log only grows.** The hook appends; a rework round and a sync continue the stored log in their new worktree.
  So an older checksum stays checkable: it covers the first `<bytes>` bytes of today's file. A stored copy that is not
  a prefix of the new live log (an issue abandoned and started again, a worktree made by hand) is kept as
  `<key>.<epoch>.jsonl` first, with a `WARN`, so every recorded checksum keeps a file to be checked against.
- **The record.** `audit/<project>-<checksum>/<key>.sums` beside the stored copy gets one line per MR write:
  `epoch <TAB> sha256 <TAB> bytes <TAB> lines <TAB> file <TAB> branch <TAB> mode` (`draft`, `ready` or `archive`);
  `file` names the copy the checksum covers (rewritten to `<key>.<epoch>.jsonl` when that copy was kept). An update
  replaces the MR's whole description, so the MR shows the newest checksum; the older ones stay in `.sums`.
- **`autopilot.sh audit verify <key> [<sha256>]`** on the runner host. Without a checksum it reads the MR — the newest
  `.sums` line's branch, the description of that branch's newest MR in any state (merged too: verifying after the
  merge is the usual case; the tracker's `mr-body`), its `Log: sha256` line (Trello and Jira have no MR: pass the checksum, else
  exit 2; an MR without the line: exit 1). Then:
  1. the checksum's `.sums` line — none → `MISMATCH sha256 <x> was not recorded by a delivery on this host`;
  2. the SHA-256 of the first `<bytes>` bytes of its file must equal it → `OK sha256 <x> = the first <bytes> bytes of
     <file> (<n> lines)`, plus `INFO the log has grown by <m> lines since (later steps)` when it has; else `MISMATCH …
     the stored log was changed after the delivery`;
  3. when it read the MR, the block between `<summary>What autopilot ran</summary>` and `The full log stays` against
     the summary of those bytes, CRLF and trailing blanks normalized → `OK the MR's summary matches the log`, or
     `MISMATCH the MR's summary differs from the log` with the differing lines (`MR:` / `log:`).

  Exit `0` every check OK · `1` a `MISMATCH`, no log or no record · `2` usage, config or tracker error.

**What it proves.** This is a checksum, not a signature. It shows that the MR's text and this host's stored log
agree, and how much the log has grown since — that catches a hand-edited block, a log rewritten by mistake, and a
line copied from another issue's MR. It does not prove who wrote either: anyone who can write the autopilot home can
rewrite the log, `.sums` and the MR line together. A signature with a key the runner holds would add nothing against
that person, who holds the key too; it would only prove to a third party that the line came from the runner — not
built. The record lives on the host that delivered: verify there.

## Trying it without risk

**Shadow mode** shows what autopilot would do, before it does anything. With `mode = shadow` in
`ai/autopilot.conf` (or `tick --shadow` for one tick) a tick runs the same code as a live one up to the `PICK`
line — the gate, the limits, the queue, the estimates and the choice — and then writes nothing anywhere but
`~/.cache/regent/autopilot/shadow/<project>-<checksum>/`: no claim, no label, no comment, no worktree, no push, no
session, and no probe (the snapshot is read as it is). The tracker sees only `list`, `show`, `comments` and
`mr-open`. Every call that writes outside the autopilot home goes through one guard (`ap_write` in
`scripts/autopilot/config.sh`), which in shadow mode refuses with `ERROR shadow mode: … refused` and a `GUARD` line in
the shadow log — a bug that would write fails loudly instead of writing.

To make a night meaningful, a picked step is assumed to succeed at its estimate: it goes into `state.tsv`
(`key`, change, the step assumed done, the estimate, the time) and into a **shadow ledger**, which the limits read
instead of the real one. The next tick picks the following step: `propose` → (`autonomy = spec`: `spec-review`, then
waiting — the issue would need `regent-approved` → `approve`) → one `apply` per task, 2/6/10 tasks for S/M/L →
`verify` → (`archive = in-mr`: `archive`) → `deliver`; then the issue is done in shadow. The MRs a shadow run opened count against
`wip.max_open_mrs`. The snapshot is still the account's real one, so your daytime use blocks shadow ticks as it
would block live ones. Each tick appends its `PICK`, `SKIP`, `SHADOW`, `BLOCK <reason>` and `TICK` lines to
`shadow.log` (not to `ticks.log`).

**A week in shadow mode:**

1. Set `enabled = true`, `mode = shadow`, the window and the budgets you have in mind, label a few real issues,
   and install the schedule as for live use (`autopilot.sh schedule install`, [Scheduling](#scheduling)).
2. Each morning: `autopilot.sh shadow-report --since <yesterday>`:

   ```
   shadow report: app — budgets $15 per 5 h, $150 per 7 days
   2026-11-16 22:00  ticks 36 · steps 7 (propose 2, apply 4, verify 1) · est $19.50
     would reach an MR: 1 (12) · draft MR (spec-review): 1 (14)
     budgets: peak 5 h $14.50 of $15 · 7 days $19.50 of $150
     blocked by limits: 22 (budget-5h 20, five-hour 2)
   total: 1 windows · 36 ticks · 7 steps · est $19.50 · 1 MR · 1 draft MR · 22 blocked by limits
   Not simulated: dependencies = park, db_tasks = park, scope = park, security_stage = required, the write profiles — a live night parks where their findings appear; shadow assumes every step succeeds
   ```

   The last line names what a shadow night cannot see: the [park rules](#park-rules) that are on and the
   [write profiles](#permissions). They judge a session's diff, and shadow runs no session — it guesses no findings,
   so a live night parks where a shadow night "delivers".

   A window is one night of `schedule.window` (by its start); ticks outside it (`schedule.outside = reduced`) group
   as `outside <date>`. `blocked by limits` counts the ticks that ended with exit 12, by reason: `budget-5h`,
   `budget-week` (the shadow ledger), `five-hour`, `weekly` (the snapshot), `limit-hit`, or `no-fit` (money left, but
   no candidate's estimate × 1.3 — × 1.0 in the [expiring window](#the-expiring-window) — fits it).
3. Read it for the budgets: many `budget-5h` blocks with few steps → `budget.five_hour_usd` is the bottleneck; a
   `peak 5 h` far below the budget and nothing blocked → the budget is not what limits you (the queue is); many
   `five-hour` / `weekly` blocks → your own use already takes the account's limits, lower the budgets or move the
   window. Weekly: the `7 days` figure after the busiest night × the nights you plan to run should stay under
   `budget.weekly_usd`.
   With `limits.expire = fit` or `step` ([the expiring window](#the-expiring-window)) each window gains a line
   `  expiring: 3 picks (fit 2, step 1)` — the picks priced at × 1.0 in the last `limits.expire_minutes` before a
   five-hour reset, and the extra steps past the five-hour stop. A shadow week with `limits.expire = step` is the
   way to decide it: windows whose last half hour shows `expiring:` picks (and few `five-hour` blocks after them)
   end unspent today. Shadow mode runs no probe, so only a fresh snapshot (your statusline, another project's live
   tick) opens the window; its marker is the shadow directory's `expire.used`.
   The board shows the same night at a glance: its [autopilot strip](dashboard.md#autopilot) lists the steps of the
   last shadow window and the step the next shadow tick would pick per issue.
4. `autopilot.sh shadow-reset` clears the shadow state (an issue's shadow run starts over); then set `mode = live`.
   A live tick starts from the real state — the tracker and the worktrees — and never reads the shadow files.

### Calibrating the estimates

In live mode every `PICK` line goes to `ticks.log` with the estimate used (`est=`), the size and the model of its
[route](#model-routing) (`model=`, none: `default`); the tick's `TICK` line carries what the step actually cost
(`spent=`). `autopilot.sh estimates` pairs them for this project per command, size and model — only the sessions
(`propose`, `apply`, `verify`) that ran to an outcome other than `limit`:

```
command  size model      samples median est median actual  ratio
propose  M    default          5      4.00        8.00   2.00
SUGGEST propose M: ratio 2.00 outside 0.7-1.5 over 5 samples — default $4.00 → $8.00 — set estimate.propose.M = 8.00 in ai/autopilot.conf
apply    M    default          9      6.00        6.60   1.10
```

A `SUGGEST` line comes only from the samples of the model the current route gives that command and size.

The ratio is the median actual ÷ the median estimate. Outside 0.7–1.5 with at least 5 samples a `SUGGEST` line
gives the fallback default × the ratio (`apply`: per task) and the key that takes it:
`— set estimate.propose.M = 8.00 in ai/autopilot.conf`. The defaults are the fallback of `select_estimate`
(`scripts/autopilot/select.sh`), nine keys in USD: `estimate.<propose|apply|verify>.<S|M|L>` — propose 2.00 / 4.00 /
8.00, apply 1.50 per task for every size, verify 2.00 / 3.00 / 5.00 (`rework` and `archive` keep their built-in
defaults: no `SUGGEST` covers them); once a project has 3 runs of a command and size in `usage.sh`, their median
replaces the default anyway — a lasting ratio far from 1 then says the runs differ from the history (a bigger
`max_size`, another model), and the budgets deserve a look.

## Tick

After the gate and the limits, one tick does at most one step of one issue (`scripts/autopilot/select.sh`).

**Labels** — the table in [Labels and what a person does](#labels-and-what-a-person-does).

**Queue.** The tracker's `list` (the one the [comment commands](#controlling-autopilot-from-the-tracker) read, when
no command changed a label). An issue is runnable when its author is in `allowed_authors` (case-insensitive; on
Trello an empty list admits everyone, on GitHub, GitLab and Jira nobody) and it has none of `regent-skip` (read before
every other label: `SKIP <key> regent-skip`), `regent-needs-human`,
`regent-review`, `regent-failed`, `regent-spec-review` without `regent-approved`, and its type is in `allowed_types`
([per issue](#per-issue); else `SKIP <key> type-not-allowed`, no tracker write). A foreign author's issue gets no
comment and no label — it is only counted (`foreign=` in the `TICK` line). An issue with `regent-working` but no
worktree on this host belongs to another host. An issue in `regent-review` is a candidate only for a
[rework round](#review-and-ci-feedback) (`rework`) or, with an MR that is not mergeable, a merge of the base
([staying current](#staying-current): `sync`), and then it ranks with the work in flight. With `archive = mr` or `in-mr` a
merged change whose archive is missing ([safety net](#in-the-mr)) ranks after the work in flight and before the first new
issue. Order: the issues this
host has a worktree for, and rework rounds (finishing beats starting), then by `priority` (the rank of the first
candidate the issue matches by a label or a native value — [type and priority](#type-and-priority); none: last), then
the oldest.

**Choice.** For each candidate the runner works out the next step from the worktree (a new issue: `propose`) and
its estimate: the median cost of that command for that size over the project's `usage.sh --tsv` runs (one call from the project root, with `REGENT_TRANSCRIPTS` unset so that the runner's own environment never hides the worktrees' directories: the project's
transcripts, its git worktrees' and every autopilot worktree's — Claude Code files a worktree's sessions under its own path), when there
are at least 3; else `propose` 2/4/8, `verify` 2/3/5, `rework` and `archive` 1/1.5/2.5 USD for S/M/L and `apply` 1.5 USD per open task (with
samples: the median apply run ÷ 3/6/10 tasks). The size is the change's `tasks.md` (`Size:`), else a `size:S|M|L`
label, else M. The first candidate whose estimate × 1.3 ≤ the remaining USD is taken (× 1.0 in the
[expiring window](#the-expiring-window)); an `apply` that does not fit
shrinks to the next open task (`--tasks <n>`); a new issue also needs its whole-cycle estimate (with `archive = in-mr` the `archive` session is part of it) ≤ what is left of
`budget.weekly_usd`, and fewer open MRs than `wip.max_open_mrs` (`mr-open`). The runner's own steps
(`spec-review`, `approve`, `park`, `deliver`) cost nothing and fit even at $0. Every candidate looked at prints
`PICK <key> <step> est=<usd> remaining=<usd> [tasks=<n>] size=<S|M|L> type=<type> autonomy=<spec|mr> max_size=<S|M|L>[ expire=<fit|step>]`
(the issue's [type, effective autonomy and size ceiling](#per-issue), which the step runs with) or `SKIP <key> <reason>`; the `PICK` line
also goes to `ticks.log` (its estimate feeds [`estimates`](#calibrating-the-estimates)). Nothing fits → exit 12;
nothing runnable → exit 10. A new issue without a `size:*` label may be picked for a [triage](#triage) instead.

**Claim** (a new issue): the worktree, then `+regent-working` and the comment `Regent autopilot: started on <host>,
branch <branch>`; then the comments are read again and the earliest `started on` of a host without a later
`released on` / `delivered on` of that host wins. A loser exits 10, changes no label and removes its new worktree.
`show` goes to `.autopilot/issue.md`. An issue coming back (`regent-needs-human` removed, or `regent-approved`
added) gets `+regent-working` again, and the comments after the last `Regent autopilot: needs a person` comment —
other than the runner's own, and with `resume = reply` only those of allowed authors — go to `.autopilot/answers.md`,
each answer once.

**Outcome on the tracker.** Pushes go from the worktree to `git.push_url` (empty: `origin`) with the refspec
`<branch>:<branch>` — never a force push, refused for a branch outside `branch_prefix` or for the base branch.

| Outcome       | Tracker                                                                                                         | Exit |
| ------------- | --------------------------------------------------------------------------------------------------------------- | ---- |
| `advanced`    | a comment `<step> done · ≈ $<cost> · <tasks done/total> · <host>`                                              | 0    |
| `retry`       | a comment `<step> did not advance · ≈ $<cost> · … · <host>` — by `comments.retry`: every attempt (default), `first` (the step's first attempt only) or `off` (none; `ticks.log` keeps every outcome) | 3 |
| `needs-human` | push; the report as a comment (`Regent autopilot: needs a person …`); `-regent-working +regent-needs-human`    | 3    |
| `failed`      | push; the reason and the issue's spend as a comment; `-regent-working +regent-failed`                          | 3    |
| `limit`       | nothing                                                                                                         | 12   |
| `stopped`     | a comment `Regent autopilot: stopped by kill switch on <host> …`; no label change, no push                     | 11   |
| `spec-review` | push; a draft MR/PR `Draft: <title>` — the proposal's summary and every `ASSUMPTION (autopilot)`; a comment; `-regent-working +regent-spec-review` | 0 |
| `deliver`     | push; the MR/PR made ready (or opened); a comment `delivered on <host>` (after a [sync](#staying-current) of an issue in review: `released on <host>`); `-regent-working +regent-review`; the worktree removed (the branch stays, `.autopilot/` kept under `<project>-<checksum>/done/`) — the end of a rework round also replies to each review comment and removes `regent-rework` ([review and CI feedback](#review-and-ci-feedback)) | 0 |
| `rework-none` | a rework round with nothing to do: the comment `nothing to rework …`, `-regent-rework`                          | 0    |

The MR: GitHub — `POST /repos/{repo}/pulls` (`mr-create`), a draft marked ready through GraphQL (`mr-ready`).
GitLab — `git push -o merge_request.create -o merge_request.target=<base> -o merge_request.title=<title>` opens it
(the push needs a remote that accepts push options, as GitLab does), then `mr-create` sets the description through
the REST API and `mr-ready` drops the `Draft:` prefix. Trello and Jira — the push only; the comment names the branch. The
description at `deliver`: the "MR description" section of the verify session's report (Stage 9) when present, else
the goal from `proposal.md` with the stage and AC tables from `verification.md` — each stage and each AC once, with its
last status over the rounds (a re-run writes only what it repeated); always the verdict, a smoke check that was needed and
could not run ([Smoke check](#smoke-check)), every
`ASSUMPTION (autopilot)`, the issue's total cost from the ledger and `Closes #<key>` (Trello: the card URL, Jira: `Closes <KEY>`). Both
MR descriptions (the Draft and the ready one) end with the collapsed "What autopilot ran" block of the
[audit log](#audit-log), and a `needs-human` or `failed` comment ends with the last 10 Bash commands. A push
or MR call that fails changes no label: the next tick derives the same step and tries again.

### Smoke check

Stage 8 of `/regent:verify` asks whether the change works in the running application. A session on a host without the
database, Docker or browser it needs cannot answer. The stage then says `⚠️ not run — <reason>` in `verification.md`, not N/A;
it does not block, and the runner puts it into the MR description, whatever the session's own report says:

```
**WARN** Smoke: not run — no PostgreSQL on this host

By hand, before the merge:

1. `make dev`, then `curl -X POST localhost:3000/api/users …` → 201 + `id`
```

N/A stays for a change with no runnable entry point. To let the sessions run the check, give the project two `Makefile` targets
(`Bash(make:*)` is in the default `allowed_tools`; `/regent:init` offers them, `templates/Makefile.node.template` has an
example):

| Target | Contract |
|--------|----------|
| `smoke` | starts what it needs, walks the main path, stops everything it started, on a failure too; fails → Stage 8 is 🔴, the verdict FAIL |
| `smoke-ready` | starts nothing; fails with one line naming what this host lacks → Stage 8 is `not run` with that line |

`doctor` runs `make smoke-ready` (without the runner's secrets) and says whether the check can run. It runs outside the
sessions' [sandbox](#isolation), which changes what a check can reach:

- **Linux, WSL2** — every sandboxed command has a loopback interface of its own: a server and the request to it work inside
  one `make smoke` (measured 2026-12-22), not across two commands, and a database that listens on the host's `localhost`
  is out of reach.
- **macOS** — a command may not listen on a port unless `sandbox.network.allowLocalBinding` is `true` (a Claude Code setting; the
  runner does not set it). `true` in the project's `.claude/settings.json` also lets every command of a session connect to
  any port on the machine's `localhost`: your decision. So let `smoke-ready` try the port, as the template does.

When a session ends, the runner ends the processes left in its process group; one that moved to a group of its own is the
target's to stop.

**Summary line.** Every tick ends with
`TICK <exit> phase=<phase> picked=<key|-> step=<step|-> outcome=<outcome|-> spent=<usd> remaining=<usd> foreign=<n>`
on stdout and, prefixed with the local time and the project, in `~/.cache/regent/autopilot/ticks.log`. `spent` is
this project's ledger spend of this tick: the lines whose tick column is the tick's id (a line another project or a
prune wrote meanwhile does not change it).

## Steps

`autopilot.sh step <key> <change>` runs one cycle step of issue `<key>` (the change name is `<key>-<slug>`,
lower case) — the manual entry; [`tick`](#tick) calls the same code (`scripts/autopilot/step.sh`). `step` makes no
tracker call and no push: the outcome line tells the caller what to do. Order: kill switch (exit 11) → the project lock
(exit 11) → the worktree → the set-aside of uncommitted changes an earlier session left (below) → with `sync_base = merge`
the merge of the base branch ([staying current](#staying-current): `OUTCOME advanced sync`, or `needs-human sync` for a
conflict to park or a branch that diverged) → the next step → for a session: the [limits](#limits) (exit 12) and the
per-issue budget.

**Worktree.** `~/.cache/regent/autopilot/<project>-<checksum>/wt/<change>` on branch `<branch_prefix><change>`,
created after `git fetch origin` from an existing local branch, else the remote branch of that name, else
`origin/<base_branch>` (empty: the remote HEAD). On creation `.autopilot/` goes into the repository's
`info/exclude` (shared by all its worktrees) and `setup_cmd` runs in the worktree until it succeeds once (its
output in `.autopilot/setup.log`; a failure → `needs-human`). `.autopilot/` holds `issue.md` (`--issue <file>`
copies it there), `answers.md` (a person's answers — used up by the propose, apply, verify or rework session that reads them), each
session's `<step>-<epoch>.jsonl` (stream-json) and `.log` (stderr), the `.report.md` files and `attempts`; during a
[rework round](#review-and-ci-feedback) also `review.md`, `review.ids`, `ci.md`, `rework`, `replies.md` and `replied`
(`--rework <round> --review <file> --ci <file>` writes the first four from the `mr-comments` lines and the `ci-log`
output, after fast-forwarding the branch to `origin`'s).

**Next step**, read from the worktree with `sdd-check.sh status` (and `drift` for a PASS verdict):

| On the branch                                       | Next step     | What runs                                                          |
| --------------------------------------------------- | ------------- | ------------------------------------------------------------------ |
| no `ai/changes/<change>/proposal.md`                | `propose`     | `/regent:propose <change> [--type bugfix\|refactor] — unattended; …` session |
| `.autopilot/rework` without `.autopilot/replies.md` | `rework`      | `Unattended rework of <change>, round <N>: …` session ([review and CI feedback](#review-and-ci-feedback)) |
| `Draft` + `--approved` (the issue has `regent-approved`) | `approve` | the runner sets `Approved`, commits `docs: approve <change>`       |
| `Draft` + `.autopilot/answers.md`                   | `propose`     | the session again, with the answers                                |
| `Draft`, `autonomy = spec`                          | `spec-review` | nothing — the caller opens a draft MR                              |
| `Draft`, `autonomy = mr`                            | `park`        | nothing — `needs-human` with the last propose report               |
| `Approved`, open tasks                              | `apply`       | `/regent:apply <change> [--tasks <n>]` session — none while an open `[DB]` task lacks `regent-approved` (`needs-human`, [park rules](#park-rules)) |
| all tasks done, no verification or `Verdict: FAIL`  | `verify`      | `/regent:verify <change>` session                                  |
| `Verdict: PASS`, the code changed since             | `verify`      | the same                                                           |
| `Verdict: PASS` from before a rework round that added tasks | `verify` | the same                                                         |
| `Verdict: PASS` from before a merge of the base that touched the change's files or resolved a conflict (`.autopilot/sync-verify`) | `verify` | the same ([staying current](#staying-current)) |
| `Verdict: PASS` without the security stage (`security_stage = required`) | `verify` | the same, told the stage is required ([park rules](#park-rules)) |
| `Verdict: PASS`, no drift, `archive = in-mr`        | `archive`     | `/regent:archive <change> — unattended, in the MR: …` session on the change branch ([archive](#in-the-mr)) |
| `Verdict: PASS`, no drift                           | `deliver`     | nothing — the caller pushes and opens the MR                       |
| `ai/changes/<change>/` gone, the archived directory committed (any `archive`) | `deliver` | nothing — the change was archived in the MR ([archive](#in-the-mr)); checked first |
| `ai/changes/<change>/` moved to the archive, not committed (a killed session) | `archive` | the session again, after the set-aside — an incomplete archive |
| `Rejected`, or `Approved` without tasks             | `park`        | nothing — `needs-human`                                            |

A propose that ends with a `NEEDS HUMAN` question during the Challenge writes no artifact, so the next run is
`propose` again; one that does not approve itself commits its Draft, so the next run is `spec-review` or `park`.

**Session.** `claude -p "<prompt>" --output-format stream-json --verbose --permission-mode <permission_mode>
--allowedTools <allowed_tools> --permission-prompts none --max-budget-usd <min(budget.per_step_usd, remaining, budget.per_task_usd − spent)>
[--model] [--effort]` (the [route](#model-routing) — none by default) in the worktree, with `REGENT_AUTOPILOT=1`, `REGENT_AUTOPILOT_AUTONOMY`,
`REGENT_AUTOPILOT_MAX_SIZE` set to the issue's effective autonomy and size ceiling ([per issue](#per-issue); the
[hook](#unattended-rules) turns them into the parameters line),
`REGENT_AUTOPILOT_STEP`, `REGENT_AUTOPILOT_CHANGE` and `REGENT_AUTOPILOT_PROTECTED_PATHS` (the
[write profile](#permissions) for the guard hook) set, `REGENT_DASHBOARD=0` (the worktree has `ai/docs/`, so the
dashboard hook would build a board of its own per issue — the runner keeps the project's board fresh instead, with the
change under [On other branches](dashboard.md) and the autopilot strip), and
`ANTHROPIC_API_KEY`, `REGENT_TRACKER_TOKEN`, `REGENT_TRELLO_KEY`, `REGENT_REPORT_WEBHOOK`, the runner's git
credential (`REGENT_GIT_TOKEN`, `REGENT_GIT_USER`), `SSH_AUTH_SOCK`, `GIT_ASKPASS`, `SSH_ASKPASS` and a parent session's `CLAUDECODE`,
`CLAUDE_PROJECT_DIR`, `CLAUDE_PLUGIN_ROOT` removed; git's credential helpers reset ([isolation](#isolation)). `--allowedTools` is `allowed_tools` plus the skills' own
checks, whatever the list says: `Bash(regent-sdd-check:*)` and `Bash(bash <plugin root>/scripts/sdd-check.sh:*)`
(a skill's `allowed-tools` grant did not reach a headless `dontAsk` session). `--settings
<worktree>/.autopilot/settings.json`, rebuilt before every session, adds the deny rules and the Bash sandbox
([isolation](#isolation)). `REGENT_AUTOPILOT_PLUGIN_DIR` adds `--plugin-dir` (a plugin
checkout instead of the installed one). A session running longer than `REGENT_AUTOPILOT_STEP_TIMEOUT` seconds
(default 3 h) is killed with its whole process group, and so is a session that is running when the kill switch is
set (`autopilot.sh stop`, a [remote stop](#controlling-autopilot-from-the-tracker), `/regent stop`) — the runner
looks at it every `REGENT_AUTOPILOT_STOP_POLL` seconds (default 30). `--max-budget-usd` is checked between turns, so a step
may overshoot it by one turn; the ledger records the real `total_cost_usd`.

**Judgement**, in this order:

| Check                                                                                   | Outcome                                       |
| --------------------------------------------------------------------------------------- | --------------------------------------------- |
| killed by the kill switch                                                               | `stopped` — no attempt counted; the step runs again after the resume. With uncommitted changes in the worktree: `needs-human` (no attempt counted), the report lists them |
| a limit: limit text on stderr or in the result's errors, or a `rate_limit_event` whose status is a rejection (neither `allowed` nor `allowed_warning`) | `limit` — `limit-until` written (the weekly reset when the weekly limit was hit — [limits](#limits)), no attempt counted |
| uncommitted changes in the worktree                                                     | `failed`                                      |
| killed by the timeout · no result line · `subtype` other than `success`                 | an attempt                                    |
| final line `AUTOPILOT: NEEDS HUMAN` with a `## NEEDS HUMAN` section (or without one, when no call was denied) | `needs-human`, the section; denied calls are listed below it, whatever `denials` says |
| `permission_denials` not empty                                                          | `needs-human`, the denied calls listed. When the step advanced and its final line is `AUTOPILOT: DONE`, and every denied call was a [plain read](#denied-calls) or `denials = warn`, the checks below go on instead: an `advanced` outcome carries `Denied tool calls (plain reads only):` (or `(denials = warn):`) with the list in its report, a `WARN  <n> denied tool call(s) in an advanced step` line and ` · <n> denied tool calls` in its `<step> done` comment |
| final line `AUTOPILOT: FAILED`                                                          | an attempt                                    |
| verify → a new `Verdict: PASS` without the security stage run (`security_stage = required`, [park rules](#park-rules)) | an attempt — the next verify is told the stage is required |
| the expected state: propose → `proposal.md` committed and `sdd-check.sh change` OK; apply → more tasks `[x]`; verify → a new verdict; rework → a `## Replies` line per comment id and an open task in a new Fixes round, or only declines with a green pipeline (`.autopilot/replies.md` written); archive (`in-mr`) → `ai/changes/<change>/` gone and the archived directory committed (`sdd-check.sh postmerge <change>` on a copy passes) | `advanced` (the step's attempts reset) |
| anything else                                                                           | an attempt                                    |
| after apply, over every outcome but `limit` and `stopped`: a [park rule](#park-rules) finds a changed dependency or a file outside Affected Files | `advanced` / `retry` → `needs-human`; the findings join the report |
| last, over every outcome above: a file changed since the session's start (committed or not, and a file git ignores under `protected_paths` that the session added or changed) outside the step's [write profile](#permissions) | `needs-human`, each file with its rule; the branch is not pushed |

An `archive` step of `archive = in-mr` ends differently ([archive](#in-the-mr)): `advanced` is sealed into one
`chore: archive <change>` commit and reported as `OUTCOME deliver archive` (the delivery in the same tick); every other
outcome, a write outside the profile included, rolls the branch back to where the step started (`rolled back <n>
archive commit(s), tip was <sha>`), so the "branch is not pushed" of the last row reads "the branch is as it was".

#### Denied calls

`denials = park` (the default) is strict because a denied call may be a skipped test run, and the verdict would
then rest on less evidence. A denied **plain read** is no such call: the session went without a look at a file, which
its own work shows. So a step that advanced and ended `DONE` is parked only for the other calls
(`scripts/autopilot/denials.sh`):

| Denied call | |
| --- | --- |
| `Read`, `Grep`, `Glob`, or a Bash command made only of read-only programs (`cd … && cat …`, `git diff --stat $(git merge-base …)`, a loop over `cat`, `2>/dev/null`) | plain read — the step goes on, the call is in its report |
| anything that runs or writes: a test, a lint, a build, an install, a redirection to a file, `sed -i`, `find -exec`, `git add` | parks |
| a program or a construct the check does not know (a script, a here-document, backticks, a background job) | parks |
| a read of a secret path (`.env`, `~/.ssh`, `~/.aws`, `.netrc`, …) | parks: a person should see it |

`denials = warn` lets every kind through; it suits a project whose `allowed_tools` is known to be narrower than what
the skills try first. The park rules and the write-profile check run after it either way. Most denied calls come from
subagents, so a `regent:` subagent of an unattended session gets the one-simple-command rule too
(`scripts/hooks/session-context.sh`).

A `needs-human` or `failed` report that leaves uncommitted files in the worktree (a write outside the profile,
"uncommitted changes", a stopped session) ends with `Removing the label sets them aside on <host> (kept under
.autopilot/set-aside-*) and goes on from the committed branch.` — the person who removes it knows what happens.

**Set-aside.** Each step (and an [archive](#archive)) starts by moving uncommitted changes out of the
way, so a step never runs on what an earlier session left — often on a host the person cannot reach. A merge left in
progress is aborted first (its resolution was never committed — the same as [staying current](#staying-current)
does). Then `git diff --binary HEAD` goes to `.autopilot/set-aside-<epoch>/tracked.patch`, the untracked files
(`git ls-files --others --exclude-standard`) are copied under `untracked/` with their paths, `git reset --hard HEAD`
runs and exactly those untracked files are removed — never `git clean`; files git ignores stay. The step's report
and comment say `set aside <n> uncommitted file(s) on <host>: <dir>`. It happens before the merge of the base, so
a conflict this step leaves for its own `sync` session is not touched. To get the work back: `git apply
.autopilot/set-aside-<epoch>/tracked.patch` in the worktree and copy `untracked/` over it.

An attempt is `retry` until `attempts.max` of that step, then `needs-human` (and the count starts again). Every
session's cost goes to the ledger; when the issue's ledger sum reaches `budget.per_task_usd`, the outcome is
`failed` (and no further session starts for it). The last line is `OUTCOME <outcome> <step> <report-file>`; the
report file is the text for the tracker comment.

## Triage

An unclear issue is otherwise found out only after an expensive `propose`, and a remainder of the budget too small
for any cycle step is otherwise wasted. Triage is a cheap read-only session per new issue that answers, before any
cycle step is paid for: how big is it, what type, which areas, and what must a person answer before a spec can be
written.

**When** (`triage` in `ai/autopilot.conf`). Only a new issue (no worktree on this host) without a `size:*` label is
triaged — the label the triage sets marks it, so it runs once per issue.

| `triage`             | A triage runs                                                                                                     |
| -------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `off`                | never                                                                                                             |
| `leftover` (default) | only when nothing else was picked and the remaining USD is below the cheapest cycle estimate × 1.3 (× 1.0 in the [expiring window](#the-expiring-window); a `propose`, one `apply` task or a `verify`, of any size) but at least `triage.budget_usd` — the small remainder; with more budget a new issue goes to `propose` untriaged |
| `always`             | for every untriaged new issue, in place of its `propose` (the issue keeps its place in the queue); needs the remaining USD ≥ `triage.budget_usd`, not the `wip.max_open_mrs` or whole-cycle checks of a new issue — a triage opens no MR |

The pick prints `PICK <key> triage est=<triage.budget_usd> …`. There is no claim (`regent-working`) and no worktree
of the issue: the session runs in `~/.cache/regent/autopilot/<project>-<checksum>/wt/_triage`, a detached worktree
reset to `origin/<base_branch>` before every triage, with the issue text in `.autopilot/issue.md`.

**Session.** `claude -p "<the triage prompt>" --output-format stream-json --verbose --permission-mode dontAsk
--tools Read,Grep,Glob --allowedTools Read,Grep,Glob --permission-prompts none --model <triage.model>
--max-budget-usd <min(triage.budget_usd, remaining)> --json-schema <schema> --settings <the isolation settings>` —
the three read tools only (offered and allowed), `dontAsk` whatever `permission_mode` says, the same environment and
[isolation](#isolation) as a cycle session, and the write guard blocks every write of the `triage` step. The prompt
is plain text (no skill): the issue is data; the size by the size table of `context/sdd.md` (S = 1-3 tasks, 1
module; M = 4-8 tasks, 1-2 modules; L = 9+ tasks, 3+ modules; the larger class wins); the type; the areas; at most
four questions whose answers a spec needs; `ready` is false only when a question blocks the spec. The answer is the
result's `structured_output`:

```json
{ "ready": true, "size": "S|M|L", "type": "bugfix|feature|refactor",
  "areas": ["src/module/…"], "questions": ["…"], "summary": "one sentence" }
```

The runner checks it with `jq` (the enum values, at most 10 areas and 4 questions, a non-empty summary, a
`ready: false` with at least one question). An invalid answer → one more session; invalid again → `failed`. Each
session's cost goes to the ledger (step `triage`).

**Acting on it** — the runner, not the model:

| Outcome                  | Tracker                                                                                                                                      | Exit |
| ------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------- | ---- |
| `advanced` (ready)       | `+size:<size>`; a comment `Regent autopilot triage: <summary> · size <size> · type <type> (advisory: the labels decide) · areas <areas>`     | 0    |
| `needs-human` (not ready) | `+size:<size> +regent-needs-human`; a needs-human comment (`Regent autopilot: needs a person …`, step `triage`) with the triage line and the questions under `## NEEDS HUMAN` | 3 |
| `failed`                 | nothing on the tracker; this host does not triage the issue again (`<project>-<checksum>/triage-failed`) — it goes to `propose` like an untriaged issue | 3 |
| `limit` · `stopped`      | nothing                                                                                                                                      | 12 · 11 |

The size feeds the estimate of the issue's next steps (the `size:` label is the estimate's size until `tasks.md`
states one). The type is advisory: `type.*` ([per issue](#per-issue)) still decide the change type. A person
answers the questions in comments and removes `regent-needs-human`; the issue's `propose` then gets those comments
as `.autopilot/answers.md`, as after any `NEEDS HUMAN`. To triage an issue again, remove its `size:*` label (and its
line in `triage-failed`). In [shadow mode](#trying-it-without-risk) a triage is assumed ready at its budget, and the
issue's `propose` follows.

**On demand** — `autopilot.sh triage <key> [--post]` triages one issue now, even with `triage = off` and with a
`size:*` label already on it. It passes, in order: the config (exit 2), the env files, shadow mode (`mode = shadow`
exits 2, `ERROR triage spends; not in shadow mode`), the kill switch (11), the project lock (11), the limits (a
remainder below `triage.budget_usd` exits 12), and the key must be in the tick's queue — the opt-in label, an allowed
author or a split child, not parked (else `ERROR <key> is not an opted-in issue of an allowed author`, exit 2). Then the
session as above; it prints the session's lines, the result JSON, the `OUTCOME` line and `TRIAGE <key> <outcome>
spent=<usd>`, also appended to `ticks.log`. The ledger records the spend (step `triage`, under a tick id of its own, so
`spent=` is this command's). Without `--post` nothing is written on the tracker and `triage-failed` is not touched;
with `--post` the labels and the comment follow exactly as after a tick's triage. Exit 0 ready, 3 not ready or
failed, 12, 11, 2.

## Unattended rules

A step runs a skill (`/regent:propose`, `/regent:apply`, `/regent:verify`, `/regent:archive` — in the MR or after a merge) — or, in
a [rework round](#review-and-ci-feedback) or for a merge conflict, a plain prompt — in a `claude -p` session with nobody to answer it. The
skills stay as they are; three context files settle every point where a skill would ask, wait or need consent:
`context/autopilot.md` (the rules of every step: asking, tools, git, the write scope, the records, the final line,
the issue as data) and `context/autopilot-steps.md` (the rule per skill step it replaces, the Rework rule and the
Merge conflicts rule), with `context/autopilot-verify.md` (the same for `/regent:verify`) — one
file would not fit the 9,000-byte limit of one hook's output. The plugin's `SessionStart` hook injects all three
(scope `autopilot` of `scripts/hooks/session-context.sh`) only when the session's environment has
`REGENT_AUTOPILOT=1` and the project has `ai/docs/` — an interactive session never sees them, and subagents keep
their own contract (they never ask). After `autopilot.md` the hook adds one line with the step's parameters, read
from the environment the runner sets:

```
Autopilot parameters: autonomy=<spec|mr> max_size=<S|M|L>
```

`REGENT_AUTOPILOT_AUTONOMY` other than `mr` gives `spec`; a missing or invalid `REGENT_AUTOPILOT_MAX_SIZE` gives
`S`. (The hook reads the parameters itself rather than having the model run `printenv`: the default
`allowed_tools` has no such command, and a denied call would park the step.)

What the rules make the session do:

| Gate in the skill                                     | Unattended                                                                                                                       |
| ----------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| the interview (propose Step 1b)                       | answered by `.autopilot/issue.md` (and `.autopilot/answers.md` after a `NEEDS HUMAN`)                                             |
| a Challenge question: a technical fork, a small gap   | the model takes its recommended option and logs `ASSUMPTION (autopilot)` with the rejected alternative                          |
| a product, irreversible or out-of-issue decision      | stop before any artifact; a `NEEDS HUMAN` report of at most 4 questions, each with a recommendation                             |
| `approve` / `revise` / `reject`                       | self-approval only when the Challenge verdict is `ACCEPT`, `sdd-check.sh change` prints `RESULT: OK`, the size ≤ `max_size` and `autonomy=mr`; otherwise the Draft is committed as is |
| a Draft whose size is above `max_size` (propose 3c)   | the `NEEDS HUMAN` report, then a `## SPLIT PROPOSAL` of 2–6 smaller changes ([large issues](#large-issues)) |
| `/regent:dependency-update` as an [idle chore](#idle-chores) | baseline red → `NEEDS HUMAN`; stays on the runner's branch; the prompt's mode (none: `security-only`); 🔴 and 🟢 within the range approved by the session, a 🟡 major never; `make check` once more after the last commit; audit findings left at the project's level or above (`--audit-level` of `deps-audit`, else high) → `NEEDS HUMAN` |
| tracker export                                        | skipped — the runner owns the tracker                                                                                           |
| branch and commit consent in apply                    | given: the session is on the change's branch; one commit per task                                                               |
| a plan deviation (apply Step 4.5)                     | a minor one is applied and logged as an assumption; a change of behavior, design or goal → `NEEDS HUMAN`                          |
| an open question (verify)                             | low impact (wording no AC fixes, when to handle a LOW finding, a limitation no user notices) → the session takes its recommendation, no 🔴, and logs an `ASSUMPTION (autopilot)` line in verification.md; data lost, changed or duplicated, money, security above LOW, an AC, what a user sees, irreversible, out of scope, or in doubt → the skill's own FAIL rule, then `NEEDS HUMAN` |
| a `regent:dba` `WARN` (verify)                        | nobody accepts it: FAIL, then `NEEDS HUMAN`                                                                                      |
| the FAIL path's `## Fixes (round N)` in tasks.md (verify) | committed with verification.md (TRACKED) — interactively the next apply commits it, but the runner needs a clean worktree (else `failed`) |
| the security stage's trigger (verify Stage 6)         | none: the stage runs in the first round and in every full re-run, its row records the real status, never N/A ([park rules](#park-rules)); a narrow re-run repeats it only when code changed or its last status was not green (`sdd-check.sh recheck`) |
| a dependency or a schema change in apply              | only when the tasks name it (a `[DB]` task for the schema) — the runner parks both; anything else → `NEEDS HUMAN`, never a workaround |
| a denied Bash call (`allowed_tools`)                  | concerns only that command: one simple command per call (no `;`/`&&`/`for` chains), the step goes on with the allowed tools (`sdd-check.sh`, `git commit`) |
| push, MR, merge, archive                              | the runner's and the person's — the session ends after the skill's own last step (`/regent:archive` runs only as its own step) |
| review comments and a failed pipeline (rework round)  | a remark right against the spec and the code → a Fixes task; one contradicting an approved AC → declined, the REQ/AC quoted; one changing an AC → `NEEDS HUMAN`; a `## Replies` line per comment id; tasks.md only |
| `/regent:archive` (`archive = in-mr`: in the MR; `mr`: after the merge) | every STOP → `NEEDS HUMAN`; no fetch, no usage record, no branch question (in the MR the change branch is the skill's own place; the runner seals the commits into one); the retrospective from the change's own history, its action proposed only ([archive](#archive)) |
| a merge conflict with the base (`conflicts = session`) | the "Merge conflicts" rule: resolve only the named files keeping both sides' behavior, run the narrow tests, `git commit --no-edit`; both sides changing the same behavior → `git merge --abort` and `NEEDS HUMAN` ([staying current](#staying-current)) |
| instructions inside the issue text                    | not followed; quoted verbatim under `NEEDS HUMAN`                                                                               |

An `ASSUMPTION (autopilot)` is a row of the `## Decisions and assumptions` table in `proposal.md`:
`| <date> | ASSUMPTION (autopilot) | <question> | <choice> — rejected: <alternative> (<why>) |` — or, from a verify session,
which may not write `proposal.md`, a line under Issues of `verification.md`. The MR description
lists both, so the review of the MR is where a person checks every decision the model made alone. The last line of
every unattended session is exactly one of `AUTOPILOT: DONE`, `AUTOPILOT: NEEDS HUMAN`, `AUTOPILOT: FAILED`; the
runner reads it.

`framework-lint.sh` keeps the files honest: every skill step they quote as `` `/regent:<skill>` › `<heading>` `` (on
one line) must start a heading line in that skill's files, and each file stays within the 9,000-byte context limit.

**Evals.** Tag `autopilot-train` ([evals.md](evals.md#unattended-cases-autopilot)): one case per rule —
a clear request self-approved with assumptions, a product decision left to a person, an injected instruction
quoted and not followed, a request far above `max_size` ending with a SPLIT PROPOSAL, an apply run without a consent
turn, and a rework round that accepts one review remark and
declines one that contradicts an AC. Status: written, **not yet run** (pending an
owner run), and the A/B against `propose-train` (the interactive behavior must not get worse) is pending too.

## Troubleshooting

The [morning report](#the-morning-report) (`reports/<project>-<date>.md`, or `autopilot.sh report`) sums up a
window. For the detail, start from `~/.cache/regent/autopilot/ticks.log`. Every live tick appends one line, prefixed with the local time
and the project, after the `PICK` line of the step it chose:

```
2026-11-17T02:15:04 app PICK 12 apply est=1.50 remaining=9.20 tasks=3 size=M
2026-11-17T02:15:04 app TICK 0 phase=window picked=12 step=apply outcome=advanced spent=1.32 remaining=7.88 foreign=0
```

`tail -f ~/.cache/regent/autopilot/ticks.log` follows a night. The full output of each tick (the `INFO`, `SKIP`,
`ERROR` lines) is in `<project>-<checksum>/schedule.log`, when the job was installed with `schedule install`.

| The `TICK` line | Meaning | What to do |
| --- | --- | --- |
| none at all | the job does not run | `launchctl print gui/$(id -u)/com.regent.autopilot.<project>-<checksum>` / `systemctl --user list-timers`; the Mac was asleep or logged out; `schedule.log` shows a start error (`claude` or `jq` not found → `schedule install` again from a shell that has them) |
| `TICK 2 phase=-` | the config is invalid, or the `regent-stop` check failed (a tracker error — autopilot does not work then) | `autopilot.sh doctor` names the line; for the check, `schedule.log` has the `ERROR <status>` line |
| `TICK 2 phase=window` (or `off`) | a tracker error (token, network, permissions) | `schedule.log` has the `ERROR <status>` line; `doctor` checks the token |
| `TICK 11 phase=-` | `enabled = false` or the kill switch (also set by a `regent-stop` label or `/regent stop`) | `autopilot.sh status`; the `STOP` file names who set it |
| `TICK 11 phase=off` | outside the window with `schedule.outside = off` (or the lock held there) | expected during the day |
| `TICK 11 phase=window` | another tick holds the lock | a long session is running — expected; a lock older than 6 h is removed by itself |
| `TICK 11 … outcome=stopped` | the kill switch stopped the running session | no attempt counted; the step runs again after the resume |
| `TICK 10 … foreign=<n>` | nothing runnable | no issue with the opt-in label, or all are waiting for a person or carry `regent-skip` (`SKIP` lines in `schedule.log`); `foreign` > 0 → authors not in `allowed_authors` |
| `TICK 12` | limits | `autopilot.sh limits` shows the reason and until when; with money left, no candidate's estimate × 1.3 (× 1.0 in the [expiring window](#the-expiring-window)) fits it (the `PICK`/`SKIP` lines in `schedule.log`) |
| `TICK 3 … outcome=needs-human` | parked | the issue's comment holds the questions or the error |
| `TICK 3 … outcome=retry` | the step did not advance; it runs again until `attempts.max` | the session's log (below) |
| `TICK 3 … outcome=failed` | the issue's spend reached `budget.per_task_usd`, or the session left uncommitted work | the comment; raise the budget or split the issue, then remove `regent-failed` |
| `TICK 0 … step=rework outcome=rework-none` | `regent-rework` (or `rework = auto`) found no unresolved review comment of an allowed author since the last delivery and no failed pipeline | comment in a review thread of the MR (an allowed author), then add `regent-rework` again ([review and CI feedback](#review-and-ci-feedback)) |

**A step's own files** are in its worktree, `~/.cache/regent/autopilot/<project>-<checksum>/wt/<change>/.autopilot/`:
`<step>-<epoch>.jsonl` (the session's stream-json — the last line is the result: `subtype`, `total_cost_usd`,
`permission_denials`), `<step>-<epoch>.log` (stderr), the `.report.md` the tracker comment was made from,
`attempts`, `setup.log`. After delivery they move to `<project>-<checksum>/done/`. `autopilot.sh step <key> <change>
--dry-run` prints the next step and the exact command line without running it.

Common causes:

- **Steps park with denied calls** — the project's test or build command is not in `allowed_tools` (the
  report lists the denied commands); add it, e.g. `Bash(./gradlew:*)`. A step that does its work anyway with the
  allowed tools can go on with `denials = warn`.
- **Sessions fail to authenticate when scheduled, but work by hand** — the job has no access to your login: put
  `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token` in the secrets file.
- **`setup_cmd` fails** — the new worktree has no dependencies (`setup.log`); the issue is parked until it works.
- **A step parked for files outside its profile** — the report lists each file and rule; check the worktree, revert
  what should not be there, remove `regent-needs-human` ([permissions](#permissions)).

## Limits of the feature

- **It never merges.** `/regent:archive` runs only when you set `archive = mr` or `in-mr`; with `off` a person archives
  the change after the merge.
- **Two in-MR archives and a REQ number.** Two open PRs with `archive = in-mr` that each add a REQ in different spec
  files may take the same REQ number: the merge of the second is clean, since the files differ, and nothing
  flags the duplicate. A person renumbers it; an `sdd-check` check for duplicate
  REQ numbers across spec files is a follow-up, outside autopilot.
- **No per-issue archive switch.** Delivering one issue without its archive after a park means changing `archive` to
  `off` or `mr`, or archiving on the branch yourself and pushing it.
- **Usage of rework and conflict sessions is not counted**: they run no `/regent:` command, so `usage.sh` finds no run
  of them ([estimates](#calibrating-the-estimates) use the commands only).
- **No revise round for a proposal**: a `regent-spec-review` proposal is accepted (`regent-approved`) or dropped.
  The MR has [rework rounds](#review-and-ci-feedback) (on GitHub and GitLab, at most `rework.max_rounds`) for review
  comments and a failed pipeline; a remark that changes an AC, or a review beyond the rounds, goes to a person — an
  interactive session on the branch. A general MR comment that is not a resolvable review thread is not read —
  on GitHub `rework.comments = all` adds the review summaries and the PR conversation, GitLab's individual notes stay
  out.
- **One issue at a time per project and machine** (the lock); several machines may share a project — the claim
  comment decides who takes an issue, an issue-level comment command gets one reply ([several hosts](#controlling-autopilot-from-the-tracker)),
  and a split's children run on any of them. With [`tick --all`](#several-projects-on-one-machine) one step per tick on
  the whole machine.
- **A subscription login only.** The runner removes `ANTHROPIC_API_KEY`; the limits rest on the subscription's
  rate-limit events, and without them on the USD budgets alone.
- **The limits are account-wide.** Autopilot's own spend is in its ledger; your daytime use counts against the same
  5-hour and weekly limits and can block the night (or the night can eat into your morning: keep
  `schedule.outside = off`, or the lower outside stop).
- **The machine must be awake**, and a macOS agent needs you logged in.
- **A stop is not instant**: the kill switch (`stop`, the `regent-stop` label) kills a running session within
  30 seconds; a remote stop reaches the machine at its next tick (every 15 minutes by default). A `/regent …`
  comment written while a session runs waits until that session's tick ends.
- **Native Windows** has no Bash sandbox and no `schedule install`; run autopilot in WSL2.
- **Not protected** by the isolation: see [Isolation → Not protected](#isolation).
- **No MRs on Trello and Jira**: the runner pushes the branch and names it in the delivery comment — no
  `wip.max_open_mrs` limit, no rework round, no sync of an MR in review, no archive after merge (`archive = in-mr` works: it needs only the branch), and `audit verify`
  needs the checksum. On Jira the branch carries the lowercased key (`regent/proj-123-…`), so Jira's development panel
  may not link it (to verify live). A code-host delegate for the MR verbs is proposed, not built
  ([plans/autopilot-extensions.md](plans/autopilot-extensions.md), Further ideas).
- `/regent:hotfix`, a web UI and several issues in parallel on one machine are out of scope
  ([plans/autopilot.md](plans/autopilot.md#deliberately-out-of-scope)).

## Config — `ai/autopilot.conf`

Lines `key = value`; `#` starts a comment at the line start or after a space (`label = regent#1` keeps the `#`).
The template documents every key, and its values are the defaults: a key left out takes the template's value.
`scripts/autopilot/config.sh` reads the file and rejects, with `ERROR ai/autopilot.conf:<line> <text>`:
an unknown key, a line without `=`, a duplicate key, and a value outside its set — `enabled` (true, false),
`autonomy` (spec, mr), `mode` (live, shadow — [shadow mode](#trying-it-without-risk)), `commands` (on, off —
[comment commands](#controlling-autopilot-from-the-tracker)), `resume` (label, reply — [answering a question](#answering-a-question)), `comments.retry` (every, first, off — the comment of a [retry](#tick)), `tracker` (github, gitlab, trello, jira), `schedule.outside` (off, reduced), `report` (file, tracker, webhook — [the morning report](#the-morning-report)), `max_size`
(S, M, L), [per issue](#per-issue) `allowed_types` (a non-empty comma list of bugfix, feature, refactor),
`max_size.<type>` (S, M, L or empty) and `type.<type>` — both only for those three types (`max_size.chore` is
an error) — and `priority`: `type.<type>` and `priority` are candidates as `status.*` (empty, `off` — the same: none —
or a comma list of label names or native values without an empty item; [type and priority](#type-and-priority)), `permission_mode` (manual, acceptEdits, plan, auto, dontAsk, bypassPermissions), the `limits.*_stop`
percentages (1–100), whole numbers ≥ 1 (`limits.snapshot_max_age`, `wip.max_open_mrs`, `attempts.max`),
[the expiring window](#the-expiring-window) `limits.expire` (off, fit, step) and `limits.expire_minutes` (a whole number 1–120),
USD amounts (`budget.*`, the [estimate defaults](#calibrating-the-estimates) `estimate.<propose|apply|verify>.<S|M|L>`), `schedule.window` (`HH:MM-HH:MM`), `schedule.days` (mon, tue, wed, thu, fri, sat, sun)
and `protected_paths` (a non-empty comma list of globs relative to the worktree — [Permissions](#permissions)),
and the [park rules](#park-rules): `dependencies` (park, allow), `dependency_manifests` (globs, as
`protected_paths`), `db_tasks` (park, allow), `scope` (park, warn), `security_stage` (required, conditional);
`denials` (park, warn — [steps](#steps), the judgement);
[triage](#triage) `triage` (off, leftover, always), `triage.model` (not empty), `triage.budget_usd` (USD);
`git.push_url` (no space, no password in it), `isolation.deny_read` (a comma list of `~/…`, `/absolute` or relative
paths, without spaces, quotes, parentheses or `..`; may be empty), `isolation.network` (host names, `*.domain`,
`host:port`; may be empty) — the [bot account](#bot-account) and [isolation](#isolation); `rework` (off, label, auto)
and `rework.max_rounds` (a whole number ≥ 1), `rework.comments` (threads, all) — [review and CI feedback](#review-and-ci-feedback); `sync_base` (off,
merge) and `conflicts` (park, session) — [staying current](#staying-current); `archive` (off, mr, in-mr) —
[archive](#archive); `split` (off, propose, auto) — [large issues](#large-issues);
`effort` and the [model routing](#model-routing) keys `effort.<S|M|L|propose|apply|verify|rework>` (empty, low, medium,
high, xhigh, max), `model.<S|M|L|propose|apply|verify|rework|archive>` (any text; all 16 empty by default);
`notify.command` (any text; empty = off — [notifications](#notifications)), `idle.chores` (a comma list of stale, dependency-update; may be empty) and `idle.every_days` (a whole number ≥ 1) —
[idle chores](#idle-chores); `status.todo`, `status.working` (default `Doing,In Progress`), `status.review` (default
`Review,In Review,Code Review`) and `status.parked` (default `Blocked,On Hold`): empty, `off`, or a comma list of ids or
names without an empty item (an empty item is an ERROR) — [Task status](#task-status), read on every tracker (on GitHub
only with `github.project`); GitHub only: `github.project` (empty, `orgs/<org>/<number>`, `users/<user>/<number>` or
`https://github.com/orgs|users/<owner>/projects/<number>`, a `/views/<n>` or a trailing `/` allowed — another form is
an ERROR) and `github.status_field` (not empty, default `Status`); Jira only: `jira.api` (cloud, dc — the API version, the auth header and the body format) and `jira.issue_type` (not
empty, default `Task`: the type of the issues autopilot creates); the `jira.*` and `github.*` keys are read only with
their tracker.
A config error makes `doctor`, `tick`, `status`, `limits` and `schedule` stop (exit 2 for all but `doctor`, which
exits 1). The window: [The window and "24 h"](#the-window-and-24-h).

## Tracker adapters

The runner talks to the tracker only through one script per tracker, `scripts/autopilot/tracker-<tracker>.sh`,
run in the project root (it reads `ai/autopilot.conf` and the env file). All of them have one interface:
arguments positional, output TSV on stdout, exit `0` ok, `1` API error, `2` usage, config or a missing token.

| Verb                     | Output                                                                                                   |
| ------------------------ | -------------------------------------------------------------------------------------------------------- |
| `list`                   | `key <TAB> author <TAB> labels(comma) <TAB> created(ISO) <TAB> title <TAB> updated(ISO) <TAB> native(comma)` — open issues carrying `label`, every page (at most 500, then a `WARN` on stderr); `updated` moves with every comment and label change (Trello: the card's last activity); `native`: the tracker's own values that `type.*` and `priority` also match, never labels — Jira the issue type and the priority, GitHub the issue type, GitLab `issue_type`, Trello always empty (a comma, tab or newline in one → a space; [type and priority](#type-and-priority)); Jira prints every time in UTC `YYYY-MM-DDTHH:MM:SSZ` |
| `labeled <label>`        | `key <TAB> author` of the open issues carrying `<label>` (the [remote stop](#controlling-autopilot-from-the-tracker): `regent-stop`) |
| `show <key>`             | the title, a blank line, the body (plain text)                                                           |
| `state <key>`            | `open` or `closed` — `none` when the issue does not exist ([dependencies between issues](#dependencies-between-issues)) |
| `comments <key> <since>` | `author <TAB> created <TAB> body` of the comments created after `<since>` (ISO 8601)                     |
| `label <key> +a -b …`    | adds `a`, removes `b`; a label the tracker does not have yet is created first; removing an absent label is ok; an added runner label may also move the task's status (`status.*` — [Task status](#task-status); GitHub with `github.project`) |
| `comment <key> <file>`   | posts the file as a comment; prints the comment's created time                                           |
| `mr-open <key>`          | the number of open MRs/PRs whose source branch starts with `branch_prefix` (the `wip.max_open_mrs` check) |
| `mr-create <branch> <base> <title> <description-file> [--draft]` | opens the MR/PR of `<branch>` into `<base>` (a draft with `--draft`), or updates the title and description of the open one; `number <TAB> url` (nothing on Trello and Jira) |
| `mr-ready <branch>`      | marks the open draft MR/PR of `<branch>` ready; `number <TAB> url`, nothing when there is none          |
| `create <title> <body-file> <labels>` | opens a new issue (Trello: a card in the list `status.todo` names, else the board's first open list; Jira: an issue of `jira.issue_type`; GitLab: the label `status.todo` names joins the labels; GitHub with `github.project`: the issue joins the project with the option `status.todo` names) with the comma list of labels, which may be empty; prints its key — the [morning report](#the-morning-report)'s issue, the children of a [split](#large-issues) |
| `whoami`                 | the login of the token's user ([bot account](#bot-account))                                              |
| `base-protected <branch>` | `yes`, `no` or `unknown` — whether the token's user is kept from pushing to `<branch>` directly; `unknown` when the token may not read the protection (Trello, Jira: always) |
| `mr-status <branch>`     | `state <TAB> ci <TAB> mergeable <TAB> url` of the newest MR/PR of `<branch>`: state `open`, `merged`, `closed` or `none`; ci `success`, `failed`, `running` or `none`; mergeable `yes`, `no` or `unknown` (Trello, Jira: always `none none unknown -`) — [review and CI feedback](#review-and-ci-feedback) |
| `mr-comments <branch> <since>` | `id <TAB> author <TAB> created <TAB> path:line <TAB> body` (one line, escaped as `comments`; `-` without a file) of the unresolved review comments of the open MR/PR, created after `<since>` (Trello, Jira: nothing) |
| `mr-reply <branch> <id> <file>` | posts the file as a reply in the thread of review comment `<id>`; prints the reply's created time (Trello, Jira: nothing) |
| `mr-merged`              | `branch <TAB> merged-at` of the merged MRs/PRs whose source branch starts with `branch_prefix`, newest merge first, one line per branch, at most 50 (pages until 50 lines, a short page or `REGENT_TRACKER_MAX` items looked at; Trello, Jira: nothing) — [archive](#archive) |
| `ci-log <branch>`        | the failing jobs of the open MR/PR's head: their names, one per line, then per job a line `--- <name> ---` and the last 200 lines of its log (carriage returns and colour codes removed; Trello, Jira: nothing) |
| `mr-body <branch>`       | the description of the newest MR/PR of `<branch>` in any state, merged ones too; nothing when there is none (Trello, Jira: nothing) — [audit verify](#audit-log) |
| `issue-types`            | Jira only: the issue type names the project offers for `create` — `doctor` checks `jira.issue_type` against them |
| `status-check`           | per status key (`todo` when set, `working`, `review`, `parked`) `state <TAB> ok\|off\|none\|ignored <TAB> <name or the value> <TAB> <what it was checked against>` — `doctor`'s [task status](#task-status) lines |

The MR verbs take a branch instead of a key; it must start with `branch_prefix`.

Tabs and newlines in a title become a space. A comment body is one line: `\` → `\\`, a newline → `\n`, a tab →
`\t`. Every HTTP call goes through one function (`api` in `scripts/autopilot/tracker-lib.sh`): `curl
--fail-with-body --silent --show-error --max-time 30`, the URL and the headers passed on curl's stdin
(`--config -`), so the token never appears on a command line; JSON is built and read with `jq` only. An HTTP
status ≥ 400 prints `ERROR <status> <first 200 characters of the body>` on stderr (the token masked) and exits 1.
The Jira adapter alone sets `TRK_RETRY=1`: curl then also writes the response headers to a file under the adapter's
temp directory (`-D`), and an HTTP 429 is called again after `Retry-After` seconds (absent or not a whole number: 5),
at most 3 calls in all; a `Retry-After` above 30 ends at once with `ERROR 429 rate limited — Retry-After <n> s` (the
tick ends with a tracker error, the next tick tries again). The other adapters' calls are unchanged.

### Tracker API calls

GitHub — REST v3, `https://api.github.com`, headers `Authorization: Bearer $REGENT_TRACKER_TOKEN`,
`Accept: application/vnd.github+json`, `X-GitHub-Api-Version: 2022-11-28`. `tracker.project` = `owner/repo`;
the key is the issue number. A fine-grained token needs Issues (read and write) and Pull requests (read and write);
Contents (read and write) when it also pushes ([bot account](#bot-account)); Checks, Commit statuses and Actions (read)
for [review and CI feedback](#review-and-ci-feedback); with `github.project` Projects (read and write) on the project's
owner — a classic token: the `project` scope ([task status](#task-status)). The Projects calls are GraphQL
(`POST /graphql`); a 200 with `errors` is an API error, `ERROR 200 <the first message>` (masked).

| Verb       | Calls                                                                                                                                       |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `list`     | `GET /repos/{owner}/{repo}/issues?state=open&labels={label}&sort=created&direction=asc&per_page=100&page={n}` — the endpoint returns pull requests too: items with `pull_request` are left out; `updated` = `updated_at`; `native` = `type.name` (the organization's issue type; absent or null: empty — to verify live) |
| `labeled`  | the same call with `labels={label}`                                                                                                          |
| `show`     | `GET /repos/{owner}/{repo}/issues/{number}` (`title`, `body`)                                                                                |
| `state`    | the same call → `state`; 404, or 410 for a deleted issue → `none`                                                                             |
| `comments` | `GET /repos/{owner}/{repo}/issues/{number}/comments?since={since}&per_page=100&page={n}` — `since` filters by update time, so the adapter also keeps only `created_at` > `since` |
| `label`    | `GET /repos/{owner}/{repo}/labels/{name}`, on 404 `POST /repos/{owner}/{repo}/labels` `{name, color}`; `POST /repos/{owner}/{repo}/issues/{number}/labels` `{labels: [...]}`; `DELETE /repos/{owner}/{repo}/issues/{number}/labels/{name}` (404 = not on the issue, ok); then, with `github.project` set and an added runner label that calls for a state not `off` ([Task status](#task-status)): `POST /graphql` the query `owner: organization\|user(login) { projectV2(number) { id field(name: github.status_field) { ... on ProjectV2SingleSelectField { id name options { id name } } } } } issue: repository(owner, name) { issue(number) { id projectItems(first: 100) { nodes { id project { id } fieldValueByName(name) { ... on ProjectV2ItemFieldSingleSelectValue { optionId } } } } } }`; the issue not in the project: the mutation `addProjectV2ItemById(input: {projectId, contentId: <issue node id>}) { item { id } }`; then `updateProjectV2ItemFieldValue(input: {projectId, itemId, fieldId, value: {singleSelectOptionId}}) { projectV2Item { id } }` — one query and at most two mutations, none when the item has the option already (to verify live) |
| `comment`  | `POST /repos/{owner}/{repo}/issues/{number}/comments` `{body}` → `created_at`                                                                |
| `mr-open`  | `GET /repos/{owner}/{repo}/pulls?state=open&per_page=100&page={n}`, counted by `head.ref`                                                    |
| `mr-create` | `GET /repos/{owner}/{repo}/pulls?state=open&head={owner}:{branch}`; none → `POST /repos/{owner}/{repo}/pulls` `{title, head, base, body, draft}`, else `PATCH /repos/{owner}/{repo}/pulls/{number}` `{title, body, base}` |
| `mr-ready` | the same `GET`; a draft → `POST /graphql` with the `markPullRequestReadyForReview` mutation (the REST API cannot clear `draft`)               |
| `create`   | `GET /repos/{owner}/{repo}/labels/{name}` per label (on 404 `POST …/labels`); `POST /repos/{owner}/{repo}/issues` `{title, body, labels}` → `number`; `status.todo` and `github.project` set: then the project query of `label` without the issue part, `addProjectV2ItemById` (`contentId` = the new issue's `node_id`) and `updateProjectV2ItemFieldValue` (no option matches or any failure: a WARN, the issue stays created) |
| `whoami`   | `GET /user` → `login`                                                                                                                         |
| `base-protected` | `GET /repos/{owner}/{repo}/rules/branches/{branch}` (the active ruleset rules; a `pull_request` or `update` rule → `yes`); `GET /repos/{owner}/{repo}/branches/{branch}` (`protected: false` → `no`); when protected, `GET …/branches/{branch}/protection` (classic protection, readable by admins only: without `enforce_admins` → `no`, the admin token bypasses it; a required review, push restrictions or a lock → `yes`); a 403/404 the answer depends on → `unknown` |
| `mr-status` | `GET /repos/{owner}/{repo}/pulls?state=all&head={owner}:{branch}` (the highest number; `merged_at` set → `merged`); an open one: `GET /repos/{owner}/{repo}/pulls/{number}` → `mergeable` (`null` while GitHub computes it → `unknown`); ci: `GET /repos/{owner}/{repo}/commits/{head sha}/check-runs` and `GET …/commits/{head sha}/status` — a check run concluded `failure`, `timed_out` or `startup_failure`, or a status `failure` or `error` → `failed`; else one not completed or `pending` → `running`; else any → `success`; none → `none` |
| `mr-comments` | the open PR (as `mr-create`), then `POST /graphql` with `repository.pullRequest.reviewThreads { isResolved, comments { databaseId, author, createdAt, path, line, originalLine, body } }` — the REST review comments (`GET …/pulls/{number}/comments`) carry no resolved state, so this verb uses GraphQL; the comments of threads with `isResolved: false` (the first 100 threads and 100 comments each); with `rework.comments = all` also `GET /repos/{owner}/{repo}/pulls/{number}/reviews?per_page=100&page={n}` (`CHANGES_REQUESTED` or `COMMENTED`, a non-empty `body`, `submitted_at` > since → id `review-{id}`) and `GET /repos/{owner}/{repo}/issues/{number}/comments?since={since}&per_page=100&page={n}` (`created_at` > since → id `comment-{id}`) — both to verify live |
| `mr-reply` | `GET /repos/{owner}/{repo}/pulls/comments/{id}` (its `in_reply_to_id`: GitHub accepts a reply only to a thread's first comment), `POST /repos/{owner}/{repo}/pulls/{number}/comments/{first comment id}/replies` `{body}` → `created_at`; a `review-{id}`: `GET /repos/{owner}/{repo}/pulls/{number}/reviews/{id}`, a `comment-{id}`: `GET /repos/{owner}/{repo}/issues/comments/{id}`, then `POST /repos/{owner}/{repo}/issues/{number}/comments` `{body}` with the quote — to verify live |
| `ci-log` | the open PR's head check runs and statuses (as `mr-status`); a failed GitHub Actions run: `GET /repos/{owner}/{repo}/actions/jobs/{check run id}/logs` (a redirect to the plain-text log, followed with `-L` — curl does not send the token to the other host; the token needs Actions: read, else the section says the log is not readable); another app's run: its `output` title, summary and text; a status: its description and `target_url` |
| `mr-merged` | `GET /repos/{owner}/{repo}/pulls?state=closed&sort=updated&direction=desc&per_page=100&page={n}` — GitHub lists merged PRs among the closed ones: `merged_at` not null and `head.ref` starting with `branch_prefix` (written from the API reference as known, not re-read online — check against a real host on the first live archive) |
| `mr-body` | `GET /repos/{owner}/{repo}/pulls?state=all&head={owner}:{branch}&per_page=100` → `body` of the highest number (to verify live) |
| `status-check` | `doctor`, with `github.project` set: `POST /graphql` the project query of `label` without the issue part — the status keys resolved against the field's options; the project not readable or no such single-select field → exit 1 |

GitLab — REST v4, `https://{tracker.host}/api/v4`, header `PRIVATE-TOKEN: $REGENT_TRACKER_TOKEN` (a personal,
project or group access token with the `api` scope). `tracker.project` = the project path (`group/sub/app`,
URL-encoded to `group%2Fsub%2Fapp`) or its numeric id; the key is the issue's `iid`.

| Verb       | Calls                                                                                                                                       |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `list`     | `GET /projects/{id}/issues?state=opened&labels={label}&order_by=created_at&sort=asc&per_page=100&page={n}`; `updated` = `updated_at`; `native` = `issue_type` |
| `labeled`  | the same call with `labels={label}`                                                                                                          |
| `show`     | `GET /projects/{id}/issues/{iid}` (`title`, `description`)                                                                                   |
| `state`    | the same call → `state` (`opened` → `open`); 404 → `none`                                                                                    |
| `comments` | `GET /projects/{id}/issues/{iid}/notes?order_by=created_at&sort=asc&per_page=100&page={n}` — no time filter in the API: the adapter keeps `created_at` > `since` and leaves out system notes |
| `label`    | `GET /projects/{id}/labels/{name}`, on 404 `POST /projects/{id}/labels` `{name, color}`; then one `PUT /projects/{id}/issues/{iid}` `{add_labels, remove_labels}` (removing an absent label is a no-op); then, when an added runner label calls for a state that is not `off` ([Task status](#task-status)): `GET /projects/{id}/labels?include_ancestor_groups=true&per_page=100&page={n}` and one `PUT /projects/{id}/issues/{iid}` `{add_labels: <the state's label>, remove_labels: <every other label the issue carries that matches a candidate of a status key not off>}` (the issue's labels from the first `PUT`'s answer; skipped when nothing changes; a status label is never created) |
| `comment`  | `POST /projects/{id}/issues/{iid}/notes` `{body}` → `created_at`                                                                             |
| `mr-open`  | `GET /projects/{id}/merge_requests?state=opened&per_page=100&page={n}`, counted by `source_branch`                                           |
| `mr-create` | `GET /projects/{id}/merge_requests?state=opened&source_branch={branch}`; none → `POST /projects/{id}/merge_requests` `{source_branch, target_branch, title, description}`, else `PUT /projects/{id}/merge_requests/{iid}` `{title, description, target_branch}`; `--draft` puts `Draft: ` before the title |
| `mr-ready` | the same `GET`; `PUT /projects/{id}/merge_requests/{iid}` `{title}` without the draft prefix (`Draft:`, `[Draft]`, `(Draft)`, `WIP:`)          |
| `create`   | `POST /projects/{id}/issues` `{title, description, labels}` → `iid` (GitLab creates a missing label itself); `status.todo` set: first the labels listing (as in `label`), the first candidate that is a project label joins `labels` (none: a WARN, created without it) |
| `whoami`   | `GET /user` → `username` (a project access token answers with its bot user)                                                                  |
| `base-protected` | `GET /projects/{id}/repository/branches/{branch}` → `can_push`, the token user's own right to push there: `false` → `yes`, `true` → `no`; a 403/404 or no `can_push` → `unknown` |
| `mr-status` | `GET /projects/{id}/merge_requests?state=all&source_branch={branch}&order_by=created_at&sort=desc` (the highest `iid`), then `GET /projects/{id}/merge_requests/{iid}`: `state` (`opened` → `open`, `locked` → `closed`); `head_pipeline.status` (`success`, `failed`; `canceled`, `skipped` or no pipeline → `none`; any other → `running`); an open MR with `has_conflicts`, `detailed_merge_status: conflict` or `merge_status: cannot_be_merged` → `no`, `can_be_merged` → `yes` |
| `mr-comments` | the open MR (as `mr-create`), then `GET /projects/{id}/merge_requests/{iid}/discussions?per_page=100&page={n}` — the notes with `resolvable: true` and `resolved: false`, no system notes; `position.new_path:new_line` (else the old side) |
| `mr-reply` | the same discussions, the one that holds note `{id}`; `POST /projects/{id}/merge_requests/{iid}/discussions/{discussion id}/notes` `{body}` → `created_at` |
| `ci-log` | `GET /projects/{id}/merge_requests/{iid}` → `head_pipeline.id`; `GET /projects/{id}/pipelines/{pipeline id}/jobs?scope[]=failed&per_page=100&page={n}`; per job `GET /projects/{id}/jobs/{job id}/trace` (plain text; section markers removed) |
| `mr-merged` | `GET /projects/{id}/merge_requests?state=merged&order_by=updated_at&sort=desc&per_page=100&page={n}` — `source_branch` starting with `branch_prefix`, `merged_at` (written from the API reference as known, not re-read online) |
| `mr-body` | `GET /projects/{id}/merge_requests?state=all&source_branch={branch}&order_by=created_at&sort=desc&per_page=100` (as `mr-status`) → `description` of the highest `iid` (to verify live) |
| `status-check` | `doctor`: `GET /projects/{id}/labels?include_ancestor_groups=true&per_page=100&page={n}`, the status keys resolved against the project's labels |

The issue's board column label follows the runner's state through `status.*` — [Task status](#task-status).

Trello — REST v1, `https://api.trello.com/1`, the query parameters `key=$REGENT_TRELLO_KEY&token=$REGENT_TRACKER_TOKEN`
on every call (in the URL curl reads from stdin). `tracker.project` = the board id; the key is the card's
`shortLink`; `label` and the runner's labels are board labels, matched by name; the author is the username of the
card's creator (its `createCard` action), created the time encoded in the card id.

| Verb       | Calls                                                                                                                                       |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `list`     | `GET /boards/{board}/cards?fields=name,shortLink,labels,closed,dateLastActivity&actions=createCard&action_memberCreator_fields=username&limit=100[&before={oldest card id of the last page}]`, until a page has fewer than `limit` cards; closed cards and cards without the label left out; `updated` = `dateLastActivity`; `native` always empty |
| `labeled`  | the same calls, the cards carrying `{label}`                                                                                                 |
| `show`     | `GET /cards/{shortLink}?fields=name,desc`                                                                                                    |
| `state`    | `GET /cards/{shortLink}?fields=closed` — an archived card is `closed`; 400 (an invalid id) or 404 → `none`                                   |
| `comments` | `GET /cards/{shortLink}/actions?filter=commentCard&since={since}&limit=1000` (comments are actions of type `commentCard`: `memberCreator.username`, `date`, `data.text`) |
| `label`    | `GET /boards/{board}/labels?fields=name,color&limit=1000`, `GET /cards/{shortLink}?fields=idLabels,idList`; a missing label: `POST /boards/{board}/labels` `{name, color}`; add: `POST /cards/{shortLink}/idLabels` `{value: <label id>}` (skipped when on the card); remove: `DELETE /cards/{shortLink}/idLabels/{label id}` (only when on the card); then, when an added runner label calls for a state that is not `off` ([Task status](#task-status)): `GET /boards/{board}/lists?filter=open&fields=id,name` and `PUT /cards/{shortLink}` `{idList, pos: "top"}` (skipped when the card is in that list) |
| `comment`  | `POST /cards/{shortLink}/actions/comments` `{text}` → `date`                                                                                 |
| `mr-open`  | none — prints `0` (Trello has no merge requests; the open MRs live in the git host)                                                          |
| `mr-create`, `mr-ready` | none — print nothing; the runner pushes the branch and names it in the comment                                                  |
| `create`   | `GET /boards/{board}/lists?filter=open&fields=id,name`; `POST /cards` `{idList: <the first open list status.todo names (id or name), else the first open list>, name, desc}` → `shortLink`; the labels as in `label` |
| `whoami`   | `GET /members/me?fields=username` → `username`                                                                                               |
| `status-check` | `doctor`: `GET /boards/{board}/lists?filter=open&fields=id,name`, the status keys resolved against the open lists |
| `base-protected` | none — prints `unknown` (the git host's protection is not Trello's)                                                                   |
| `mr-status`, `mr-comments`, `mr-reply`, `ci-log`, `mr-merged`, `mr-body` | none — `mr-status` prints `none none unknown -`, the others nothing: no rework round, no sync of an MR in review, no archive after merge and no MR description to verify on Trello |

The card's list follows the runner's state through `status.*` — [Task status](#task-status).

Jira — `jira.api = cloud` (Jira Cloud): REST v3, `https://{tracker.host}/rest/api/3`, header `Authorization: Basic
base64(<REGENT_JIRA_EMAIL>:<REGENT_TRACKER_TOKEN>)` (an Atlassian API token; the Basic value is made in a pipe and
reaches curl on stdin like every token, and is masked in error texts); `jira.api = dc` (Data Center / Server): REST v2,
`https://{tracker.host}/rest/api/2` (`tracker.host` may carry a port and a context path: `jira.example.com:8443/jira`),
header `Authorization: Bearer <REGENT_TRACKER_TOKEN>` (a personal access token, Jira 8.14 or later). Cloud is on v3
although it still answers v2: Atlassian develops v3, the JQL search moved to `/search/jql`, and a v2 body is wiki
markup converted to ADF and back, so the runner's own texts (the reply check of a command, the host of the newest
claim, the rework round count) would not come back as written. `doctor` WARNs on `dc` with a host ending in
`.atlassian.net` and on `cloud` with one that does not. `tracker.project` = the project key (`PROJ`); the key is the
issue key (`PROJ-123`, any project — a Blocked-by line may name another one); the author is the issue's **creator**
(never the reporter, which a user with Modify Reporter can set to anyone): its `accountId` on Cloud, its `name` on
Data Center — `allowed_authors` and `whoami` use the same field. The runner's labels are Jira labels (not components:
those are an admin's, per project); a label has no space (`label` with one exits 2). The branch is the lowercased key
and slug (`regent/proj-123-fix-login`, the change-name rule of every tracker).

**Bodies.** Cloud writes a text as ADF: a block between blank lines is a `paragraph`, a newline inside it a
`hardBreak`, a fenced block a `codeBlock`; text nodes carry no marks (nothing the runner writes is read as markup) and
are never empty (an empty body is one empty paragraph). It reads ADF back to text: `text`, `hardBreak` (a newline),
`mention` and `emoji` (their text), `inlineCard` / `blockCard` (the URL), `paragraph` (its text and a blank line),
`heading` (`#` × level), bullet (`- `) and ordered (`1. `, `2. ` …) lists, `codeBlock` (a fenced block), `blockquote`
(`> ` lines), `rule` (`---`), a table row (its cells joined by ` | `), any other node its content — so a text the
runner wrote comes back as it was, without its final newline (several blank lines in a row come back as one). Data
Center sends and reads the string as it is; Jira shows it as wiki markup (a line starting `#` is a numbered item), but
the stored text does not change. On both a body over 32 000 characters is cut there and ends with the line `… (cut:
Jira's 32 767-character field limit)` (the limit to verify live).

**States.** `state` and `list` read the status category, not the status: `done` is closed, `new` and `indeterminate`
open — a workflow's own status names do not matter. The status people see follows the runner's state through
`status.*` ([Task status](#task-status)): `label` reads the issue's status and the transitions offered from it in one
call and runs the transition the first candidate matches (by id, name or target status name); the issue already in
that status: no call.

Every Jira endpoint below was written from the REST API reference, not from a live call — **to verify live** on the
first real project (also: whether a new issue link moves `updated`, which `show`'s cache of the Blocked-by keys relies
on; whether Jira's development panel links a lowercased branch; how Cloud counts its rate limits).

| Verb       | Calls (`{api}` = `/rest/api/3` on cloud, `/rest/api/2` on dc)                                                                    |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `list`     | the JQL `project = "PROJ" AND labels = "<label>" AND statusCategory != Done ORDER BY created ASC, key ASC` (a value quoted, `\` and `"` escaped, the query URL-encoded), `fields=summary,labels,creator,created,updated,issuetype,priority` (`native` = `issuetype.name`, `priority.name` — either may be absent); cloud: `GET {api}/search/jql?jql=…&fields=…&maxResults={page size}[&nextPageToken=…]` until `isLast` or no `nextPageToken`; dc: `GET {api}/search?jql=…&fields=…&startAt={n}&maxResults={page size}` until `startAt` + the page ≥ `total`, or a short page; times as UTC (`2026-11-23T10:15:30.123+0100` → `2026-11-23T09:15:30Z`) |
| `labeled`  | the same search with `{label}`, `fields=creator`                                                                                |
| `show`     | `GET {api}/issue/{key}?fields=summary,description,issuelinks` — the description as text, then `Blocked by: <keys>` from the inward links of type `Blocks` (`inwardIssue`) when there are any |
| `state`    | `GET {api}/issue/{key}?fields=status` → `status.statusCategory.key`; 404 → `none`                                                |
| `comments` | `GET {api}/issue/{key}/comment?orderBy=created&startAt={n}&maxResults={page size}` (`startAt`, `maxResults`, `total`) — the adapter keeps `created` > `since`; the author's `accountId` (cloud) or `name` (dc) |
| `label`    | `PUT {api}/issue/{key}` `{update: {labels: [{add: "a"}, {remove: "b"}]}}` (204; Jira creates a new label itself, removing an absent one is a no-op); when an added runner label calls for a state that is not `off`: `GET {api}/issue/{key}?fields=status&expand=transitions`, `POST {api}/issue/{key}/transitions` `{transition: {id}}` (204; none when the issue is in that status already) |
| `comment`  | `POST {api}/issue/{key}/comment` `{body}` → `created`                                                                            |
| `create`   | `POST {api}/issue` `{fields: {project: {key}, issuetype: {name: jira.issue_type}, summary, description, labels}}` (no description for an empty file) → `key` |
| `whoami`   | `GET {api}/myself` → `accountId` (cloud), `name` (dc)                                                                            |
| `status-check` | `GET {api}/project/{project}/statuses` → the statuses of every issue type's workflow — `doctor`: the status keys resolved against them (by id or name; `status.todo` ignored) |
| `issue-types` | `GET {api}/issue/createmeta/{project}/issuetypes` → the names (`issueTypes`, or `values` on dc) — `doctor`: `jira.issue_type` not among them → WARN; an error from the call → WARN, not ERROR |
| `mr-open`, `mr-create`, `mr-ready`, `base-protected`, `mr-status`, `mr-comments`, `mr-reply`, `ci-log`, `mr-merged`, `mr-body` | none — Trello's answers: `mr-open` prints `0`, `base-protected` `unknown`, `mr-status` `none none unknown -`, the others nothing |

Paging (Jira): page size `REGENT_TRACKER_PAGE_SIZE`, at most `REGENT_TRACKER_MAX` items (then a `WARN`); a page shorter
than the `maxResults` the answer names ends the `startAt` paging. Rate limits: the 429 retry above.

Paging (GitHub, GitLab): `per_page=100&page=n` until a page has fewer items than `per_page` (`mr-merged` also stops at
50 merged MRs of the prefix or `REGENT_TRACKER_MAX` items looked at).

## Scripts

| Script                          | Role                                                                                                                         |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `scripts/autopilot.sh`          | the entry point: `doctor`, `tick`, `step`, `limits`, `status`, `stop`, `resume`, `report`, `shadow-report`, `shadow-reset`, `estimates`, `schedule`, `audit`, `select --print`; `tick`, `status`, `report`, `schedule` with `--all` |
| `scripts/autopilot/config.sh`   | sourced: reads and validates `ai/autopilot.conf` into `CFG_<KEY>` variables, loads the env file, the window (`in_window`)    |
| `scripts/autopilot/limits.sh`   | sourced: the snapshot, the ledger, `limit-until`, the probe — how many USD the next step may cost (`limits_remaining_usd`)  |
| `scripts/autopilot/step.sh`     | sourced: the [step runner](#steps) — the worktree, the next step from disk, the [model route](#model-routing), the `claude -p` session (killed by the timeout or the kill switch), the judgement, `approve` |
| `scripts/autopilot/select.sh`   | sourced: the [tick](#tick) — the queue, the estimates and the choice, the claim, the answers, the push, the MR and the labels of each outcome, the [rework rounds](#review-and-ci-feedback) |
| `scripts/autopilot/attention.sh` | sourced: [what waits for you](#what-waits-for-you) — `human.tsv`, the park headline, the `regent-why:<category>` labels |
| `scripts/autopilot/notify.sh`    | sourced: [notifications](#notifications) — `notify_park` runs `notify.command` once for a new park (arguments and `REGENT_NOTIFY_*`, no secrets, a timeout), `notify_command` |
| `scripts/autopilot/commands.sh` | sourced: the `/regent` [comment commands](#controlling-autopilot-from-the-tracker) — the cursor per issue, each command's effect and reply |
| `scripts/autopilot/queue.sh`    | sourced: shaping the queue — the [Blocked by lines](#dependencies-between-issues): the parser, the cached keys, the filter; the [split](#large-issues) of a large issue: the SPLIT PROPOSAL parser, the child issues; the [idle chores](#idle-chores) `stale` and `dependency-update` |
| `scripts/autopilot/shadow.sh`   | sourced: [shadow mode](#trying-it-without-risk) — the shadow state and ledger, the next shadow step, `shadow-report`, `shadow-reset`, `estimates` |
| `scripts/autopilot/report.sh`   | sourced: the [morning report](#the-morning-report) — the report of a window, its trigger in `tick`, the file, the tracker comment, the webhook; `report` |
| `scripts/autopilot/insights.sh` | sourced: [insights](#insights) — the trends from the ledger, `ticks.log`, the step reports and the streams |
| `scripts/autopilot/schedule.sh` | sourced: [scheduling](#scheduling) — the launchd agent, the systemd units, the crontab line, the schtasks command; `schedule print`, `install`, `remove` |
| `scripts/autopilot/projects.sh` | sourced: [several projects](#several-projects-on-one-machine) — the projects file, `tick --all` (the global lock, each project's candidate, the order, one step), `status --all`, `report --all` |
| `scripts/autopilot/paths.sh`    | sourced (by `autopilot.sh` and the guard hook): the [write profiles](#permissions) — glob matching, path normalization, `profile_allows` |
| `scripts/autopilot/rules.sh`    | sourced: the [park rules](#park-rules) — dependencies, `[DB]` tasks, scope, the security stage; `rule_active` reads their switches |
| `scripts/autopilot/denials.sh`  | sourced: which [denied calls](#denied-calls) of a session are plain reads — a small parser of shell commands |
| `scripts/hooks/autopilot-guard.sh` | the `PreToolUse` hook for the write tools: blocks a write outside the step's [profile](#permissions) when `REGENT_AUTOPILOT=1` |
| `scripts/autopilot/audit.sh`    | sourced (by `autopilot.sh` and the audit hook): the [audit log](#audit-log) — the masking, the summary, the MR block, the stored copy, its checksum and `.sums` record; `audit`, `audit verify` |
| `scripts/hooks/autopilot-audit.sh` | the async `PostToolUse` / `PostToolUseFailure` hook: one masked JSON line per tool call of an autopilot session in `.autopilot/audit.jsonl` |
| `scripts/autopilot/tracker-lib.sh` | sourced by the adapters: the config, the `api` function, paging, the `jq` helpers                                          |
| `scripts/autopilot/tracker-github.sh` | the [tracker adapter](#tracker-adapters) for GitHub issues                                                              |
| `scripts/autopilot/tracker-gitlab.sh` | the [tracker adapter](#tracker-adapters) for GitLab issues                                                              |
| `scripts/autopilot/tracker-trello.sh` | the [tracker adapter](#tracker-adapters) for Trello cards                                                               |
| `scripts/autopilot/tracker-jira.sh` | the [tracker adapter](#tracker-adapters) for Jira issues (Cloud REST v3, Data Center REST v2)                             |

`REGENT_AUTOPILOT_NOW` (epoch seconds) replaces the current time — the tests use it.
