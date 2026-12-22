# Dashboard — the SDD cycle as a kanban board

`/regent:dashboard` (or `scripts/dashboard.sh` directly) shows every change of a project in HTML: the
**Board** tab has a band per cycle stage, strung on the cycle rail, and a card per active change, the **Archive**
tab a table of closed changes, both open the details of a change in a side panel, and the **Insights** tab aggregates the
history (throughput, lead time, cost, verification). It is the visual counterpart of
`/regent:status`: the same files on disk, the same "Where am I?" stages.

## Running it

Nothing to run while you work in Claude Code. In an SDD project (`ai/docs/`), the plugin's hooks rebuild the board
in the background (`scripts/hooks/dashboard-refresh.sh`, registered in `hooks/hooks.json`):

| Hook | When | Build |
|------|------|-------|
| `SessionStart` | a session starts | full (also checks every archived file) |
| `Stop`, `SubagentStop` | a turn or a subagent ends | quick |
| `PostToolUse` (Write, Edit, Bash…) | tools work during a long turn | quick, at most every 20 s |
| `SessionStart` (startup, resume, clear) | a session starts, is resumed or cleared — in every project | none: `scripts/hooks/run-version.sh` records the Regent version of the session for [usage](#usage-metrics) |

The hook returns at once (about 0.1 s) and leaves the build to a background process, so Claude does not wait.
Hooks run outside the model: no tokens, no plan limit. The board has one path per project,
`~/.cache/regent/boards/<project>-<checksum>/index.html` (the plugin option `boards_dir` or `REGENT_BOARDS` changes the root), so a browser tab
left open follows every session of the project. Two sessions in one project share the board: one build runs at
a time, and a request during a build makes it run once more (a full one when a full one was asked for). When the last session ends nothing is left running;
the board keeps its last state.

Every board also keeps the **home page across projects** up to date: `~/.cache/regent/boards/index.html` lists the
projects, what waits on you in any of them and a link to each board — one tab instead of one per repo (see
[Home page across projects](#home-page-across-projects)).

The plugin option `dashboard` off, or `REGENT_DASHBOARD=0`, turns the background refresh off: the hook exits
before any work — no build, no price fetch, no file. `/regent:dashboard` still builds the board on demand.
Autopilot sessions run with `REGENT_DASHBOARD=0`: their worktrees get no board of their own. The runner itself builds
the project's board (full) before a session, every 3 minutes while it runs (`REGENT_AUTOPILOT_BOARD_EVERY`, seconds) and
at the end of every tick that held the project's lock — not in shadow mode, and not with the switch above off.

`/regent:dashboard` builds the board at once and opens it in the browser. Outside Claude Code, in the project root:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh --open             # build, open the browser
bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh --watch            # rebuild every 3 s until Ctrl-C
bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh --watch 10 --out .board
bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh --export ~/board.html   # one self-contained file to send
```

The script prints `Board: <path>`; nothing lands in the project. With `--export` it prints `Snapshot: <file>` —
see [Snapshot export](#snapshot-export).

## How it works

```
ai/changes/*/**.md ────────► dashboard.sh ──► data.js ◄── every 2 s ── index.html (copy of templates/dashboard.html)
ai/changes/archive/*/**.md ─┤      ├────────► active/<dir>.js  ◄── when a change is opened, ──┤
ai/specs/*.md ──────────────┘      ├────────► archive/<dir>.js ◄── again when it changed     ─┤
                                   └────────► specs/<domain>.js ◄── when a domain is shown ───┘
                                                                     dashboard-lib.js, dashboard-insights.js, dashboard-specs.js
                                                                     (copies of templates/)
```

- `data.js` holds **one summary per change**, active and archived alike — the fields the cards and the archive
  table show (see [Summary fields](#summary-fields)) — plus the requirements index (`sdd-check.sh index`), the
  usage records of `usage.sh`, the changes of other branches (`ghosts`, see
  [Changes on other branches](#changes-on-other-branches)), the archived changes touched outside the cycle (`stale`,
  see [Changed outside the cycle](#changed-outside-the-cycle)), the idle threshold (`idle`, see [Time on the board](#time-on-the-board)), the
  signature of every `active/<dir>.js` (`sigs`) and `specs/<domain>.js` (`ssigs`) and, only with `ai/autopilot.conf`,
  the state of autopilot (`autopilot`, see [Autopilot](#autopilot)). It holds no file content: its size
  grows by one short line per change. It is a single `window.regentBoard({...})` call, rewritten only when the
  data changed; a guard in front of it reloads a tab that still runs the page of a version before `active/`.
- `active/<dir>.js` and `archive/<dir>.js` hold the files of one change and the date and subject of every
  `commit: <hash>` recorded in its `tasks.md`; an active one also the lines of its health and preflight checks (see
  [Health on the card](#health-on-the-card)) and what it shares with the other active changes (see
  [Overlap on the card](#overlap-on-the-card)). The page loads the file only when that change is opened. For an
  active change `data.js` names the checksum of its file (`sigs`); when the checksum changes while the panel is
  open, the page loads the file again and keeps the panel, its tab and its scroll. A build rewrites only the
  files whose content changed and removes the file of a change that is gone.
- `specs/<domain>.js` holds one main spec (`ai/specs/<domain>.md`) for the [Specs tab](#specs-tab), written,
  signed and removed the same way as `active/<dir>.js`.
- One parser for both: `CHANGE_AWK` in `dashboard.sh` reads a change — active or archived — once, writes its
  summary and its file. The board view derives nothing from file content; the page parses the files of a change
  only for its side panel (cycle time, timeline, tasks, verification runs, the rendered files). `dashboard.test.sh`
  compares the two on fixtures: the card built from a summary must equal the one built from the files.
- Four values of a card are not in the files of the change: its health (`sdd-check.sh change`), its preflight
  (`sdd-check.sh preflight`, full builds only) and its drift (`sdd-check.sh drift`), all cached per change, and its
  overlap with the other active changes (`sdd-check.sh overlap`), one answer for all of them — see
  [Collector caches](#collector-caches).
- The archive part is rebuilt only when the archive changed: the first build of a run compares every file
  under `ai/changes/archive/` with the last build; a `--watch` tick checks only the mtime of
  `ai/changes/archive/`, which changes when `/regent:archive` moves a change in (on Windows a stat per file
  costs seconds with a long history). An edit inside an already archived change shows on the next run.
- `index.html` is a static page without dependencies. It loads its data through `<script>` tags (that
  works from `file://`, where `fetch` is blocked), polls `data.js` every 2 s and re-renders only on a change,
  so an open side panel and its scroll survive the refresh.
- The page is four files, all copied to the board on every build (also by the hooks) when they differ from the
  plugin's (`PAGE_FILES` in `dashboard.sh`): `index.html` (markup, styles, the board, archive and panel
  rendering, events), `dashboard-lib.js`, its logic without the DOM — the card of a change from its summary, the
  stage of a change, parsing of the artifacts and the specs, usage aggregation, the markdown renderer — and the
  views kept apart from `index.html`: `dashboard-insights.js` (Insights tab) and `dashboard-specs.js` (Specs
  tab). The page loads them with plain `<script src>` tags, the logic first: no modules, no build. A new tab goes
  into a file of its own; a top-level name may be declared once across them (`dashboard.test.sh` checks it).
  See [Tests](#tests).
- File content is HTML-escaped before the markdown is rendered — an artifact cannot inject markup or scripts.

### The board directory

`~/.cache/regent/boards/<project>-<checksum>/` (or `--out DIR`), readable by the user only:

| Path | Content | Written |
|------|---------|---------|
| `index.html`, `dashboard-lib.js`, `dashboard-insights.js`, `dashboard-specs.js` | the page, its logic and its views | when they differ from the plugin's |
| `data.js` | summaries, index, usage, signatures | when the data changed |
| `specs/<domain>.js` | one main spec of `ai/specs/` | when that spec changed; removed with the spec |
| `active/<dir>.js` | files and task commits of an active change | when that change changed; removed with the change |
| `archive/<dir>.js` | files and task commits of an archived change | when the archive changed |
| `usage-cache/<session>.tsv`, `.state` | parsed usage of a session and where its parse stopped | when its transcript grew |
| `usage-cache/.version` | the version of the `.tsv` records (another one: every session still there writes its `.tsv` again) | when it differed |
| `checks/<dir>.health` | `sdd-check.sh change` of an active change: its key, the ERROR / WARN counts, the lines | when the key changed; removed with the change |
| `checks/<dir>.preflight` | `sdd-check.sh preflight` of an active change in Propose / Approved: its key, the ERROR / WARN counts, the lines | on a full build, when the key changed; removed when the change moves past Approved, is gone, or a tick finds its key outdated |
| `checks/<dir>.drift` | `sdd-check.sh drift` of a verified active change: its two keys, the number of changed files | when a key changed; removed with the change or its `Verdict: PASS` |
| `checks/overlap` | `sdd-check.sh overlap`: its key, a line per pair of active changes that share something | when the key changed; removed with `REGENT_BOARD_OVERLAP=0` |
| `checks/index` | `sdd-check.sh index`: its key, the requirements index | when a main spec changed |
| `checks/stale` | `sdd-check.sh stale`: its key, the WARN lines (archived changes touched outside the cycle) | on a full build, when `sdd-check.sh`, HEAD or a file under `ai/changes/` changed; removed with the archive |
| `checks/branches` | the changes of other local branches and worktrees: its key, a line per change | on a full build, when a branch tip, a worktree or a change file of a worktree changed; removed with `REGENT_BOARD_BRANCHES=0` |
| `checks/commits` | the address of a task commit derived from the `origin` remote: its key (the checksum of the remote URL), the address with `{sha}` | on a full build, when the remote URL changed; removed with a `REGENT_BOARD_COMMIT_URL` pattern or `none`, or without git |
| `.body`, `.archive`, `.asums`, `.ssums`, `.astamp`, `.usage`, `.cfiles`, `.hook-at`, `.lock`, `.active.new/`, `.specs.new/` | build state: the last body of `data.js`, the archive part, the checksums of `active/` and `specs/`, the files of the active changes, stamps and locks | every build |
| `.indexed` | the directory above the board and the board's name, for its line in `index.js` (see [Home page across projects](#home-page-across-projects)) | on a full build; removed when there is no index |

### Home page across projects

The directory that holds the boards (`~/.cache/regent/boards/`, the root `boards_dir` / `REGENT_BOARDS` sets, or
the directory above `--out DIR`) gets a page of its own next to them:

| Path | Content | Written |
|------|---------|---------|
| `index.html`, `dashboard-lib.js` | the home page (a copy of `templates/dashboard-index.html`) and the board's logic | on a full build when they differ from the plugin's, or when missing |
| `index.js` | a line per board: `window.regentIndex({"dir", "project", "path", "generated", "sig"})` — its directory, the project name and absolute path, the time and signature of its `data.js` | when `data.js` of a board was rewritten, on every full build, and by a board with no line yet |
| `.index.lock` | the lock of `index.js` | during a write |

- The page reads `index.js` every 3 s and the `data.js` of every board whose signature changed, and counts with
  the board's own logic (`projectSummary()` in `dashboard-lib.js`): per project the active changes per column,
  what waits on you, the tasks done, the archived changes and the cost on this machine (of the active changes /
  of all changes). **Your move** lists what waits on you in every project, ranked like on a board; a row opens
  that change on its board. Nothing is counted twice: `index.js` names the boards, `data.js` stays the only data.
- Boards build in the background at the same time (one build per board, any number of boards): `index.js` is
  read and rewritten under a lock (`mkdir .index.lock`, removed after a minute when a build was killed), through a
  temporary file moved in. A build that waits more than 5 s for the lock skips the index; the next one writes it.
- A line whose board directory is gone is dropped by the next write — a removed board leaves the page with the
  next full build of any other.
- A hook tick that changes nothing does not touch `index.js`; one that rewrote `data.js` rewrites its line (the
  root is read from `.indexed` in the board, no process for it). Full builds also refresh the two page copies.
- No index when the directory above the board lies inside the project (`--out .board`): the script never
  writes to the project. Tests and smoke runs pass `--out` (or `REGENT_BOARDS`) under a temporary directory, so
  the index lands there, not in `~/.cache/regent/boards/`.

### Snapshot export

`dashboard.sh --export FILE` writes the board as **one HTML file** to attach to a merge request or send to a lead:
it opens anywhere, offline, with no other file and no Regent.

- **What it holds:** the page (`index.html` with `dashboard-lib.js`, `dashboard-insights.js` and
  `dashboard-specs.js` inlined), `data.js` and every file the page would load on demand — `active/<dir>.js`,
  `archive/<dir>.js`, `specs/<domain>.js` — so every tab and every panel works: all files under `ai/changes/`
  (active and archived) and `ai/specs/`, the health, preflight, drift, overlap and stale-archive answers, the
  changes of other branches (a worktree by its directory name, not its path), and the usage records.
- **What it does not hold:** transcripts or prompts — usage is per run (command, times, tokens, the
  API-equivalent cost), measured from the transcripts on **this machine** only, so work done on another machine
  is missing; the absolute path of the project. The snapshot is the state at export time (the stamp says
  "Snapshot of <time>") and never polls.
- **Where it builds:** in a temporary directory, removed afterwards; nothing is written to the board directory,
  the home page or the project. The collector and usage caches of the project's board (or of `--out DIR`) are
  copied in when present, so an export after a recent build takes about a second; without them it runs every
  collector, like a first build. Not with `--watch`, `--hook` or `--open`.
- **Inlining:** each file of the data becomes a function in `window.regentSnapshot`, which the page runs instead
  of loading the file; every `<` of the data (always inside a JSON string) is written as `\u003c`, and `<!--` and
  `</script` of the page files as `\x3C!--`, `\x3C/script`, so no artifact text can close the script it stands in.
- The file is readable by you only (like the board); it carries the full text of the changes — check what a
  change holds before you send it outside the team.

### Editor, ticket and commit links

`data.js` carries four top-level fields for links: `root` (the absolute project root; on Git Bash a Windows path),
`editor`, `tickets` and `commiturl`.

- **Editor.** Every file tab of the side panel (active and archived changes) gets **Open in <editor>** above the
  file. `REGENT_BOARD_EDITOR` picks the editor:

  | Value | Link |
  |-------|------|
  | `vscode` (default) | `vscode://file/<path>` |
  | `cursor` | `cursor://file/<path>` |
  | `idea`, `phpstorm`, `webstorm` | `<value>://open?file=<path>` — the IDE's URL handler (JetBrains Toolbox) must be installed |
  | `none` | no link |

  Any other value gives the default. The list is `EDITORS` in `dashboard-lib.js` and the `case` in `dashboard.sh`
  — keep them the same.
- **Tickets.** `REGENT_BOARD_TICKET_URL` — an `http(s)` address with `{id}` for the ticket key, e.g.
  `https://jira.example.com/browse/{id}` — turns the `Ticket` of `proposal.md` into a link on the card, in the
  panel and in the archive table. A pattern without `{id}` or with another scheme is ignored; a key with anything
  but letters, digits, `-`, `_`, `.`, `#` stays text. The pattern comes from the variable only: the
  `ai/docs/git-workflow.md` of the projects names the ticket key in commit subjects but no address in a form a
  script can read, so the board does not parse it.
- **Commits.** The hash of a task commit (`commit: <hash>` in `tasks.md`) links to the repository's web UI — in the
  Tasks list of the panel and on the timeline — with the full hash git dated it by (else the hash `tasks.md`
  records). The address comes from the `origin` remote (`git config remote.origin.url`; ssh `git@host:group/repo.git`,
  `ssh://…`, `git://…` and `http(s)://…`, `.git` and a trailing `/` dropped):

  | Host | Link |
  |------|------|
  | `github.com` | `https://github.com/<owner>/<repo>/commit/<sha>` |
  | any other host | `https://<host>/<group>/<repo>/-/commit/<sha>` — GitLab style (self-hosted GitLab included) |

  Credentials in the remote (`https://user:token@host/…`) are dropped — they never reach `data.js`, `checks/` or
  a snapshot; an ssh port is dropped too (the web UI does not live there), an `http(s)` port stays. A local path or
  a `file://` remote, a one-segment path or a character outside letters, digits and `. _ ~ / -` gives no link. Another
  host type (Bitbucket, Gitea with another path) takes `REGENT_BOARD_COMMIT_URL` (plugin option `board_commit_url`):
  an `http(s)` address with `{sha}` for the hash, e.g. `https://bitbucket.org/team/repo/commits/{sha}`; a pattern
  without `{sha}`, with another scheme, with credentials (`@` before the path), a space or a quote is ignored and the
  remote decides; `none` turns the links off. The remote is read on **full builds only** (one `git config` call) and
  cached in `checks/commits`; a hook tick and a `--watch` tick reuse the answer.
- **Snapshot.** An export (`--export`) leaves `root` empty: no editor link and no absolute path leave the machine.
  The ticket pattern and the commit address stay (they are web addresses, not local paths; the commit address
  never holds credentials), so tickets and commits are links in the snapshot too.
- Set the plugin options `board_editor`, `board_ticket_url` and `board_commit_url` (`/config`), or the variables in
  the shell that starts Claude Code or in the `env` of the project's `.claude/settings.json`, so the hook builds see
  them; `/regent:dashboard` and a run by hand read the same (see [Plugin options and variables](#prices)).
- **Per project.** The plugin options are your defaults for every project; `board_ticket_url` and `board_commit_url`
  in a project's `.claude/regent.conf` override them there — Jira in one project, Trello
  (`https://trello.com/c/{id}`, the card's short link as the Ticket) in another. `board_editor` is personal and is
  never read from the project file.

### Summary fields

| Field | Change | From |
|-------|--------|------|
| `name`, `dir`, `archived` | both | the directory name (`archived`: its date prefix) |
| `type`, `status`, `ticket`, `created`, `summary` | both | `proposal.md` (`summary`: the first line under "Summary"; `created`: `Created`, else the legacy `Data utworzenia`, else the first legacy `Date` / `Data` row when it holds a date — see [Cycle time](#cycle-time)) |
| `size`, `done`, `total` | both | `tasks.md` |
| `verdict`, `vdate` | both | `verification.md`, the top header (the latest round; `vdate`: `Date`, else the legacy `Data`) |
| `cost`, `active`, `regent` | archived | `usage.md` |
| `cmdcost` | archived | `usage.md`, its Runs table: per command `[command, runs, cost]` (`/regent:` dropped), in the order the commands first ran |
| `vruns`, `vfail` | both | `verification.md`: the number of runs (one per stage table, so the `## Run 1` section adds none); per failed stage of a run `[run, stage number, stage name]` (a stage fails as on the card: its first marker is ❌, 🔴, `FAIL` or `BLOCK`) |
| `reqs` | both | the requirements the change touched: per REQ number the letters of what it did — `a`, `m`, `r` for a heading under ADDED, MODIFIED, REMOVED of a delta (`specs/*.md`), `t` when a task of `tasks.md` names it — and, after a `:`, the domains of the deltas that name it (`{"REQ-001":"tm:auth","REQ-007":"t"}`); for the [Specs tab](#specs-tab). A board built before the domains has the letters only and still reads |
| `why` | archived | the reason of an abandoned change: the `ABANDONED: <reason>` row `/regent:archive --abandon` writes to the History table of the main spec (`W` record of the manifest) |
| `place`, `updated`, `drift` | active | `"active"`, the last commit of the directory, `sdd-check.sh drift` (cached) |
| `touched` | active | the modification time of the newest file of the change (epoch seconds; `0` without one) — one `stat` over the files the build already checksums |
| `health` | active | `[errors, warnings]` of `sdd-check.sh change` (cached) |
| `preflight` | active | `[errors, warnings]` of `sdd-check.sh preflight` (cached, full builds only; `[0,0]` for a change it does not check) |
| `overlap` | active | `sdd-check.sh overlap` (cached): per other active change `[name, how many items they share]` — the items themselves are in `active/<dir>.js`; `[]` with `REGENT_BOARD_OVERLAP=0` |
| `origin`, `proposal`, `verification` | active | `Origin` of `proposal.md`; whether the two files exist — the stage of the change |
| `todo`, `layers` | active | `tasks.md`: the first unchecked task (`--tasks <n>`), done / total per layer |
| `stages` | active | `verification.md`: per stage its number, name, status and the run that checked it last |

A new field is one short value read by `CHANGE_AWK` from a file it already scans (`scan()`), printed in
`flush()` and read by `cardModel()` in `templates/dashboard-lib.js`. A value that is not in the files of the
change comes from a cached collector: `drift`, `health` and `preflight` per change in the `C` record of the manifest,
`overlap` — one answer for all changes — in the file the `O` record names.

### Health on the card

The board runs `sdd-check.sh change <name>` for every active change — the check `/regent:propose`,
`/regent:apply`, `/regent:verify` and `/regent:archive` stop on — so a format error shows before the command
is run, for no tokens:

- **Card.** `2 errors, 13 warnings` in the signal line at the foot of the card, red with an error, ochre with warnings
  only; nothing when the change is clean.
- **Draft.** A change still being written — no proposal yet, a proposal or a `/regent:hotfix` stub in `Status:
  Draft` (the stages `incomplete`, `draft` and `hotfix`, `DRAFT_STAGES` in `dashboard-lib.js`) — misses files and
  holds template placeholders by design, so its chip is muted instead: `draft: 4 to fill` (every health line and
  preflight warning), grey, the counts per check in the tooltip. A preflight **error** (a REQ number collision) is
  no unfinished part: that chip stays red. Once the change leaves those stages (approved, rejected, another
  Status) the full chip returns. The panel lists the same lines, with a note that they are expected.
  `sdd-check.sh` reports them as before.
- **Side panel.** A **Health** section on the Overview tab lists the ERROR and WARN lines, errors first, the
  first 10 open and the rest folded; a line that names a file of the change opens that file's tab. The text
  of a line is escaped like every other artifact text.
- **Which changes.** Active ones, in every stage. `sdd-check.sh change` reads `ai/changes/<name>/` only, so
  archived changes (also abandoned ones) have no health; a change that is just being written (a proposal
  without `design.md`, `tasks.md` or a delta) counts those as errors, as the check does, under a muted chip (see
  Draft above).

Health is **board-only**: it is no stage, changes no column, flag or next command, and has no counterpart in
`/regent:status` — it is not in the stage table below, and the lint does not compare it.

### Preflight on the card

The board runs `sdd-check.sh preflight <name>` — the check `/regent:propose` (3a) and `/regent:archive` (Step 0)
stop on — for the changes that have not started implementation, so a REQ number taken in the meantime shows
before the archive collides:

- **What counts.** What `preflight` reports: an ADDED number that already exists in `ai/specs/`, in another active
  change, in the main specs of the default branch or (WARN) in a delta of another branch; a MODIFIED / REMOVED
  REQ that does not exist; AC a MODIFIED block would lose ([sdd-check.md](sdd-check.md)). INFO lines are dropped.
- **Which changes.** Active ones in **Propose** (a proposal with any Status but `Rejected`) or **Approved** with
  no task checked off, and with a delta (`specs/*.md`). A change without a delta has nothing to collide; a change
  in Apply or later has passed the check.
- **Card.** No chip of its own: its counts join the health chip (`1 error, 2 warnings`), whose tooltip names
  each check with its own counts.
- **Side panel.** A **Preflight** section on the Overview tab, after Health, lists its ERROR and WARN lines the
  same way (errors first, the first 10 open, a line naming a file of the change opens that file's tab).
- **When.** On **full builds only** (a run by hand, `/regent:dashboard`, the `SessionStart` hook): it reads the
  default branch and greps every branch, so it is not constant-time (about 0.2 s per change; the changes without
  a cached answer run up to 8 at a time — 13 changes after a fetch add 0.7 s to a full build). A hook tick (`turn`, `tool`) and a `--watch`
  tick show the cached answer while sdd-check.sh, the main specs, the deltas of the active changes and the
  archived changes are those it was computed for, and nothing otherwise — the next full build runs it again.
  A cached answer of a change that has moved past Approved is not shown.

Preflight is **board-only**: it is no stage, changes no column, flag or next command, and has no counterpart in
`/regent:status` — it is not in the stage table below, and the lint does not compare it.

### Overlap on the card

The board runs `sdd-check.sh overlap` once for all active changes: two changes that touch the same thing
each get a flag naming the other one, before their merges collide.

- **What counts.** A path of "Affected Files" in both `design.md` — read by the same parser as
  `sdd-check.sh drift` and `drift-key` — or a REQ / INV number of the same domain in both deltas (a REQ under
  ADDED, MODIFIED or REMOVED; an INV under INVARIANTS — the shared INV numbers of a domain are one item,
  `INV-1…3/5 in auth`). Paths are compared as text (a line reference such as `src/x.ts:57` is dropped),
  no file has to exist: the same path; a directory and a path under it; a pattern with `*` or `?` and a path
  it matches (as a git pathspec, `*` also matches a `/`). A bare file name (no slash) stands for `*/name` too,
  so `login.ts` meets `src/auth/login.ts`. Two different patterns are not compared — what they share depends
  on the files on disk.
- **Card.** `overlaps sso` (ochre) in the signal line at the foot of the card, with three or more changes
  `overlaps sso and 2 more`; the tooltip says how many items each pair shares (`sso: 3 shared items`), and lists
  them once the files of the change are loaded (a search, an opened panel).
- **Side panel.** An **Overlap** section on the Overview tab: per other change its name (it opens that change)
  and the first 6 shared items, with the count of the rest. The full list: `sdd-check.sh overlap`.
- **Where.** `data.js` keeps per other change its name and count only (`[["sso",3]]`), so the board needs no
  file to draw the card; the first 6 items go to `active/<dir>.js` (`overlap`), loaded with the panel. On a
  project with 23 active changes `data.js` went from 33.9 KB to 25.8 KB.
- **Off.** The plugin option `board_overlap` off, or `REGENT_BOARD_OVERLAP=0` in the environment: no `sdd-check.sh overlap`, no overlap on the cards or in
  the panel, the cache (`checks/overlap`) removed.
- **Which changes.** Active ones; archived changes never overlap.

Overlap is **board-only**: it is no stage, changes no column, flag or next command, and has no counterpart in
`/regent:status` — it is not in the stage table below, and the lint does not compare it.

### Collector caches

`sdd-check.sh change` and `sdd-check.sh drift` run once per change, `sdd-check.sh overlap` once for all of
them, and then only when their answer can have changed; the answers are kept in `checks/` of the board directory. A board built with the cache equals one
built without it (`dashboard.test.sh` compares them).

| Collector | Runs again when |
|-----------|-----------------|
| health (`change`) | a file of the change changed (checksum, size, name; added or removed), git started or stopped tracking one (TRACKED mode: an untracked artifact of an approved change is an error), a main spec in `ai/specs/` changed (tasks refer to its REQ numbers), `ai/` moved between TRACKED and LOCAL, or `sdd-check.sh` itself changed (a plugin update) |
| preflight (`preflight`) | **full builds only**, for a change in Propose / Approved with a delta, and then when `sdd-check.sh` changed, a main spec changed, a delta of any active change changed, an archived change came, or a tip of any local or remote-tracking branch moved (`git for-each-ref`, one call per full build); a hook tick and a `--watch` tick run nothing |
| stale (`stale`) | **full builds only**, and then when `sdd-check.sh`, HEAD or any file under `ai/changes/` changed (one `find` and `cksum` over `ai/changes/` per full build); a hook tick and a `--watch` tick keep the last answer |
| overlap | `design.md` or a delta (`specs/*.md`) of any active change changed, a change came or went, or `sdd-check.sh` itself changed; never with `REGENT_BOARD_OVERLAP=0` |
| index (`index`) | a main spec in `ai/specs/` changed (checksum, size, name; added or removed), or `sdd-check.sh` itself changed — a build with no spec changed starts no process for it |
| commits (`git config remote.origin.url`) | **full builds only**, when the URL of the `origin` remote changed; never with a `REGENT_BOARD_COMMIT_URL` pattern or `none` |
| branches (`git for-each-ref`, `git grep`) | **full builds only** (a run by hand, `/regent:dashboard`, the `SessionStart` hook), and then when a tip of another local branch moved, a worktree came, went or switched branch, or a `proposal.md` / `tasks.md` of another worktree changed; a hook tick (`turn`, `tool`) and a `--watch` tick keep the last answer |
| drift | `sdd-check.sh` changed, or the key of `sdd-check.sh drift-key <name>` changed: the verified commit, the paths of "Affected Files", the tree diff from that commit to HEAD under those paths, the modified tracked files under them and their content |

Drift is looked up in two steps, so a build with nothing new starts no process per change: first the files of
the change plus the state of the whole repo (`sdd-check.sh drift-key`: HEAD, every modified tracked file and
its content) — the same as for the cached answer means the same answer; only when that differs, the key of
the change itself. A commit or an edit outside the paths of a change costs one `drift-key` call for it (about
0.05 s), not a drift run; the keys of all changes that need one are asked before the changes are read, up to
8 at a time. A drift run itself compares every file changed since verification in two git processes, however
many there are (0.3 s for 490 files; it was two processes per file, 8 s). On the largest local board (23
active changes, 15 verified, two of them compared over the whole repo) a hook build after a commit or an edit
of a source file takes 1.4 s; it took 11.7 s. Safety over speed: an answer is kept only when the key is the same after the run as
before it (the hooks build while an agent edits and commits); an answer drift could not compute (`Commit HEAD`
not available locally) is not kept; a file deleted since verification that lies on disk untracked — drift
reads it, the repo state does not show it — always takes the second step.

### Changes on other branches

The board reads the working tree, so on the default branch it shows none of the changes in flight on feature
branches. Under the stages, at the end of the cycle rail, **On other branches** lists them as read-only ghost cards:

- **Which.** Every active change (`ai/changes/<dir>/proposal.md`, not the archive) of every **local** branch other
  than the one checked out here, read from the branch tip without a checkout (one `git grep` over all of them),
  and of every other **worktree** of the repository, read from its files on disk — so a change not committed yet
  in a worktree shows too, and a branch checked out in a worktree is read from there. Remote branches are not
  read and nothing is fetched. In LOCAL mode (`ai/` not versioned) branches carry no changes; only worktrees do.
  A change already archived on its branch (`archive = in-mr` of the autopilot) is not active there: no ghost card.
- **What.** Name, branch (`(worktree)` when read from one), `Status` of the proposal and done / all tasks of
  `tasks.md` — no stage, flag, next command or side panel, and no files on the board. A change on several
  branches is one card: the branch with the most tasks done, the others counted.
- **Skipped.** A change that is also in this working tree, active or archived under its name: the board already
  shows it (a branch that is behind still carries a change archived here since).
- **Cost.** Not constant-time (a `git grep` over every branch), so it runs on **full builds only** — a run by
  hand, `/regent:dashboard`, the `SessionStart` hook — and then only when a branch tip, a worktree or a change
  file of a worktree moved (`checks/branches`). A hook tick (`turn` after every answer, `tool` during one) and a
  `--watch` tick keep the last answer; a board that has none yet shows none until the next full build.
- **Off.** The plugin option `board_branches` off, or `REGENT_BOARD_BRANCHES=0` in the environment: no ghost cards, no git call for them, the cache removed.

Board-only: `/regent:status` reads the working tree only; it is no stage and the lint does not compare it.

### Autopilot

In a project with `ai/autopilot.conf` ([autopilot](autopilot.md)) the Board tab opens with one strip above the desk
(above *Your move* and the stages, across both): what the unattended runner of this machine is doing for the project.
Without the file nothing changes — `data.js` has no `autopilot` key and is byte for byte what it was. The file lies in
the project's SDD directory (`<dir>/autopilot.conf`, `dir` of `.claude/regent.conf`, `ai` by default); outside `ai` the
object carries its path (`"conf"`) and the strip names it.

- **State**, on a node of the rail's vocabulary, in the order a tick's gate checks it: *Stopped* (red pencil) —
  `ai/autopilot.conf` invalid (its first `ERROR` line), the kill switch `STOP` set (its text, e.g. who sent
  `/regent stop`) or `enabled = false`; *Waiting for the window* (hollow) — outside `schedule.window` with
  `schedule.outside = off`, with the time it opens (and a limit that outlasts it); *Limits until HH:MM* (ochre) —
  `limit-until`, the snapshot's five-hour or weekly stop, or a spent budget, with the reason; *Shadow* (hatched) —
  `mode = shadow`; *Working* (ruled blue; pulsing while a tick holds the project's lock, with its start and host).
  The window and the end of a limit are epochs the page compares with its own clock, so the strip turns over when
  the window opens or a limit ends without a rebuild. Under it: `mode`, `autonomy` and the window.
- **Two meters — the account's limits**, one plan for every project and session of the account: the 5-hour and the
  weekly use of the rate-limit snapshot (`~/.cache/regent/limits.json`, your own sessions included), each with the
  time it resets and a mark at autopilot's stop (`limits.five_hour_stop`, `limits.weekly_stop`); ochre from 80 % of the
  stop, red pencil at it. A window whose reset passed after the read shows `? · reset HH:MM passed`, muted — the
  snapshot's use belonged to the window before. While the [expiring weekly
  window](autopilot.md#the-expiring-weekly-window) is open, the weekly mark is the stop in force and a line says
  *Expiring weekly window open until HH:MM*. Under them how old the snapshot is (meters muted past 15 minutes). Without a snapshot one
  line says *Account use unknown* instead of a zero. The snapshot comes from [the status line](statusline.md) of a CLI
  session or a tick's probe.
- **Autopilot's own spend**, one line under the meters: the ledger's spend in the last 5 hours and 7 days (its ticks
  only, every project of the machine, as the limits count it) against `budget.five_hour_usd` and
  `budget.weekly_usd` — or `REGENT_BUDGET_FIVE_HOUR_USD` / `REGENT_BUDGET_WEEKLY_USD` from the environment or the
  secrets file (only these two names are read from it); ochre from 80 %, red pencil when spent.
- **The last tick** of this project in words (`12 apply: advanced, spent $1.25`, `nothing to do`, `blocked by limits`)
  and, folded, the last 20 `ticks.log` lines of the project (newest first).
- **The shadow plan**, when shadow mode has left `shadow.log` or `state.tsv`
  ([trying it without risk](autopilot.md#trying-it-without-risk)): the last window of `shadow.log` — its ticks, the
  estimate, the ticks blocked by limits by reason and, in tick order, the steps its ticks assumed done — and per issue
  of `state.tsv` the step the next shadow tick would pick (`shadow_next` without the tracker: the size and autonomy of
  the issue's last `PICK` line, `apply` with its task number; a `spec-review` is followed by `approve` once the issue
  has `regent-approved`; a delivered issue drops out). Titled *for tonight* while the window is open or the next one
  starts today.
- **Waiting for you · N** (the *human* state, a filled node) — after *Stopped* and before the window: the last live
  tick found nothing else to run (`idle`) and `human.tsv` ([autopilot.md](autopilot.md#what-waits-for-you)) holds N
  items that wait for a person (`needs-human`, `failed`, a Draft proposal to approve, an archive MR that conflicts with the base, a `Blocked by` line that names
  nothing, a parked archive). Not in shadow mode. In every other state the detail adds *· N waiting for you*. Below the
  strip a block lists the items — kind, the issue (a link only for an `https` address), title, why, what to do, since
  when — headed with the age of the snapshot (*as of …*, the last queue a tick read; dimmed while the strip says *Stopped* or
  the mode is shadow) and, folded, the informational ones: *blocked* by another issue and *in review* (an open MR, an open archive
  MR); the fold stays as it was left when the page refreshes.
- **The `autopilot` tag** after the name of a card — and of a change on another branch, where autopilot's worktrees
  show — that autopilot works on: a worktree `<project>-<checksum>/wt/<change>` of this machine, or a change name that
  starts with the issue key of a `TICK` line in the strip (`picked=`, as `select.sh` names a change: `<key>-<slug>`).

`autopilot_part` in `dashboard.sh` builds the object on every build (quick ones too) from the autopilot home
(`REGENT_AUTOPILOT_HOME`, default `~/.cache/regent/autopilot`) and the snapshot (`REGENT_LIMITS_FILE`): it sources
autopilot's own `scripts/autopilot/config.sh` and `limits.sh` in a subshell (`config_load`, `in_window`,
`window_bounds`, `limits_check`, `_ledger_sums`, `_snap_read` — jq; without jq no snapshot) and reads `STOP`, the
lock's `owner`, `wt/`, `ticks.log`, `shadow/<project>-<checksum>/shadow.log` and `state.tsv` as they are. Read-only
and offline: no tracker call, no `claude`, no probe, nothing written to the autopilot home — `human.tsv` and `archive.parked` of the project (what the last tick left; `attn_header`, `attn_items` of `scripts/autopilot/attention.sh`) become `"human"`. A snapshot (`--export`)
leaves it out: it is the state of this machine, not of the project. Every text of it reaches the page through `esc()`.

### Two versions, one board

Two plugin versions may build the same board directory (a session on an older checkout, a schedule job of another
install). `scripts/lib/regent-version.sh` reads a plugin's version; `dashboard.sh` writes `<board>/.writer` (version,
tab, plugin root) with every build. A build of an **older** version than the one in `.writer` — when that root still
exists and is another one — leaves the board alone: a hook exits silently with 0, a manual build prints an `INFO` line
and the board's path and exits 0, `--watch` skips each round. `--force` builds anyway. The home page has its own
`.writer`. `data.js` carries `"writer"` (the version); when an older version rebuilds a board that already has a
`.writer`, the next build of the newer version marks `data.js` with `"older"` and the page shows *An older Regent
version writes this board* for 24 hours (a plain upgrade from before 2.3.0 shows nothing).
A `.writer` that no build has touched for more than 60 minutes is ignored: every build of a version stamps it (its
time moves), so a newer plugin root that still exists on disk but is no longer used does not block this version for good.

## Columns

They follow "Where am I?" in `/regent:status` (Step 3.7): the same signals on disk, the same stages, the same
next command. The stage decides the column and the flag on the card:

| Stage in `/regent:status` | Column | Flag on the card | Next command |
|---------------------------|--------|------------------|--------------|
| change incomplete | Propose | incomplete | `/regent:propose` |
| hotfix follow-up, the proper fix is pending | Propose | hotfix follow-up | `/regent:bugfix` |
| proposal awaits acceptance | Propose | awaits your approval | `/regent:propose` |
| rejected at the proposal stage | Propose | rejected | `/regent:archive` |
| ready for implementation | Approved | — | `/regent:apply` |
| implementation in progress | Apply | — | `/regent:apply` |
| implemented, unverified | Verify | unverified | `/regent:verify` |
| verification failed | Verify | verification FAIL | `/regent:verify` |
| ready to close | Close | verified | `/regent:archive` |
| — | Close | code moved after verification | `/regent:archive` |
| — | Propose | `Status: <value>` | `/regent:propose` |
| — | Archived | abandoned | — |
| — | Archived | — | — |

The rows without a stage are the board's own: the drift warning `/regent:status` prints under its table, a
`Status` that is none of `Draft` / `Approved` / `Rejected`, and the changes of the Archive tab ("Archived" is the
last step of the cycle in the side panel, not a column). A failed verification shows its verdict in the flag
(`verification FAIL`).

One table, three places: `skills/status/SKILL.md` Step 3.7 is the source, `STAGES` in
`templates/dashboard-lib.js` is what `stageOf()` puts on a card, and this table documents it. The lint
(`scripts/framework-lint.sh`, section 5c) compares the stage names and next commands of the skill with the
page, and every row of the page with this table — a difference is an ERROR of `make check` that names the
files and the row. A change of the stages starts in the skill; the lint then points at the rest.

Beside the stages (above them in a narrow window), **Your move** lists the changes that wait on you (a proposal to approve, a hotfix follow-up
to finish, verification to run or fix, a rejected change, code moved after verification) with the reason and the command to copy; the header
sums it up in one sentence. An empty stage keeps its place in the sequence as one line (`No changes`). The look —
tokens, type, layout, components — is [dashboard-design.md](dashboard-design.md).

### Time on the board

What the board measures against the clock of the browser, at every render and every 2 s poll — not against the
time of the build, so a label goes away by itself when the builds stop:

- **Live run.** A run whose last API call (the end of the run in the `R` record of `usage.sh`) is younger than
  60 s shows on its card as `apply · running 3m · regent:backend-dev`: the command, the time since the run
  started, and the agent type of its last call (none when that was the main session). The lane header of that
  stage says `running`. The hooks rebuild at least every 20 s while tools work (the `tool` throttle), so a
  live run stays marked; a model that works for a minute without a tool call drops the mark until the next build.
- **Idle.** A card says `idle N days` from the **last activity** of the change by the calendar of the browser,
  from the first whole day on; from the threshold on it turns into a muted warning. The last activity is the
  newest of three dates the board already has (`activity()` in `dashboard-lib.js`): `updated` (the last commit
  of the change directory), `touched` (the modification time of its newest file — what a project whose `ai/` is
  not committed has) and the end of its last run (the usage records); the tooltip and the panel header name it
  (`Last activity 2026-11-10 (a file edit)`). A checkout or a pull that rewrites the files counts as an edit. The
  threshold is 7 days, the same for every stage; the plugin option `board_idle`, or `REGENT_BOARD_IDLE=<days>` in
  the environment of `dashboard.sh` (the shell that starts Claude Code, for the hooks) changes it, `0` turns the warning off, and a
  value that is no whole number gives the default. A card with a live run shows no idle days. **sort by idle**
  in a lane header orders that lane by idle time, the longest first (a change without any activity date last);
  the browser remembers the choice per lane.
- **Tab title and icon.** When changes wait on you, the title starts with their count — `(2) Regent board ·
  project` — and the tab icon gets a violet dot, so a pinned tab is enough to notice. The icon is an inline SVG
  (a `data:` URI): no file, it works from `file://`.
- **Local time.** Run times (the Usage tab, the runs on the timeline) are in the browser's time zone.
  `usage.md` keeps its times in UTC, as written; the panel converts them.

These are **board-only**: the live run, `idle` and the sort are not stages and have no counterpart in
`/regent:status` — they are not in the stage table above, and the lint does not compare them.

### Cycle time

The Overview tab of the side panel (not the card) shows the days each step of the cycle took, with a bar per
step and the dates at its ends; the header line gives the whole span, `Created` to the archive date. Computed
by `cycleTimes()` in `dashboard-lib.js` from what the panel already loads — `active/<dir>.js` or
`archive/<dir>.js` — so `data.js` has no field for it:

| Step | From | To |
|------|------|----|
| Propose | `Created` of `proposal.md` | the first task commit |
| Apply | the first task commit | the last task commit |
| Verify | the last task commit | `Date` of `verification.md` (the header: the latest round) |
| Close | `Date` of `verification.md` | the archive date (the prefix of the archive directory) |

- Older artifacts: a proposal without `Created` gives its legacy `Data utworzenia`, else its first `Date` or `Data`
  row (`| Date | 2026-05-19 |`) when that row holds a date — the header of a decisions table (`| Date | Type | …`)
  does not; a verification header without `Date:` gives its legacy `Data:`. Both parsers read them alike
  (`CHANGE_AWK`, `model()`); they go with the other legacy readers ([roadmap](roadmap.md)).
- Task commits are the `commit:` hashes of done tasks in `tasks.md`, dated by git (the committer day); a hash
  git does not know has no date.
- The step the change is at — by its column; Approved counts to Propose — runs until today by the calendar of
  the browser (`N days so far`); the steps after it have no time yet. A failed verification keeps Verify open.
- A step without both dates shows `—`; a step whose end comes before its start (a stale verification header)
  counts 0 days. An archived change without a date prefix has no Close time and no total. An abandoned change
  archived from the proposal shows the total only.

Board-only, like the time above: `/regent:status` does not report it.

### Subagent budget

The Usage tab of a change (and a chip on the card of an active one) compares its subagent runs with the ceiling of
[`context/sdd.md` → Subagent budget](../context/sdd.md) for the size `tasks.md` states (`Size: S/M/L`): a table
of the commands with their agent runs, the ceiling and the agents (`spec-writer 1, architect 1`), the whole
cycle last, and a warning per command or cycle over its ceiling (`/regent:apply: 4 agent runs, ceiling 3 for
size M`). Computed by `budgetInfo()` in `dashboard-lib.js` from the usage the board already has:

- **Agent run** — one subagent transcript (`<session>/subagents/agent-<id>.jsonl`) in a run: a subagent resumed
  later in the same run is one run, as the resume policy of `context/sdd.md` counts it. `usage.sh --tsv` writes
  the count per agent type as the last column of its `M` records.
- **Per command** — the runs of a command add up over all its runs in the change (a second `/regent:verify`
  counts against the same ceiling), the high end of its range in `context/sdd.md` (`2-3` → 3). The whole cycle
  counts `/regent:propose`, `apply`, `verify` and `archive`; other commands (`/regent:bugfix`, …) are listed
  without a ceiling (1 run per delegating step).
- **No size** in `tasks.md` (or before it exists): the counts without a ceiling and without a warning.
- **Sessions parsed before agent runs were counted** whose transcript is gone (Claude Code deleted it) cannot be
  counted: their runs are left out and the tab says the counts are a lower bound; with no countable run there
  is no budget table.
- **Archived change** — from the `## Agent runs` table `usage.sh` writes at the end of `usage.md` (both variants:
  command, agent, runs, over the runs it could count; a `Lower bound:` line when it left some out).
  `usageFromMd()` reads it into the same shape as the live usage. A `usage.md` written before the table has no
  agent runs: no budget table.

- **Card.** A change over a ceiling gets `over budget` (ochre) after its cost in the signal line at the foot of the
  card; the tooltip names each command over its ceiling and the whole cycle when it is over too
  (`/regent:apply: 4 agent runs, ceiling 3 for size M`). `budgetChip()` computes it from what the card already
  has — the usage records of `data.js` and the size of the summary — so it needs no summary field, and the card and
  the panel give the same chip (`dashboard.test.sh` compares them).

The ceilings are kept in `BUDGET` of `dashboard-lib.js`, between `budget-table` markers; `make check`
(`framework-lint.sh`) compares them with the table of `context/sdd.md`, so the page cannot drift from the
rule. Board-only: `/regent:status` does not report it.

The theme button in the header cycles Auto (follows the system), Light and Dark; the browser remembers the choice.

### Full-text search

The search box of the header filters the board by the name, type, ticket and summary of a change from the first
character. From two characters on it also searches the **files of the active changes** (the files the panel
shows as tabs, the health lines and the preflight lines — labelled `Health` and `Preflight`): a change with a hit
stays on the board, and its card lists the first three lines that hold the term — `design.md:42 …the line, the
match marked…` — and how many more there are; a line above the lanes counts the hits. Case does not matter (beyond
ASCII too); the term is plain text, not a pattern. Clicking a hit opens the panel on that file, scrolled to the
block that holds its line: the panel renders a file with the source line of every block (`md(text, 1)` puts
`data-line` on each heading, paragraph, list item, table and table row, code block and quote; a comment that spans
lines keeps the numbers right), and `blockAt()` in `dashboard-lib.js` picks the innermost block with the greatest
line at or before the hit. A page without the tags falls back to the old approximate way (the n-th rendered block
with the term). A hit in the health or preflight lines opens the overview.

**The archive, on request.** The files of the archived changes are never loaded for a search by themselves — a long
archive would mean hundreds of files. While a term is active, the line above the lanes and the Archive tab offer
**Also search the archive (N changes)**: it switches to the Archive tab and loads `archive/<dir>.js` of every
archived change, 6 at a time, with the progress in the line above the table (`Searching the archive: 12 of 80
changes loaded, 5 lines so far.`). A row stays when its name or summary matches or a file holds the term, and lists
its first three hits like a card (`usage.md` is left out — the Usage tab shows it); a hit opens the archived
change's panel on that file at its line. The request lasts while the search box holds a term: an emptied box
turns it off; the files already loaded stay for the next one.

The files come from `active/<dir>.js`, loaded on the **first search** — not with the board, not on the poll —
and again only when `data.js` names a new signature for one of them, as for an open panel. Each file is searched
once per term. On the largest project at hand (23 active changes, 716 KB of `active/*.js`) loading all files
takes about 6 ms in Node and a search 1–3 ms. Board-only: `/regent:status` does not search file content.

## Archive tab

`ai/changes/archive/` as a table, newest first, grouped by month: archive date, name and summary line, type,
ticket, tasks, verdict (or "abandoned"), days from `Created` to the archive. Filters by type and abandoned,
the search box of the header, 100 rows at a time ("show more") — the page stays fast with thousands of
closed changes.

### Changed outside the cycle

The board runs `sdd-check.sh stale` once for the whole archive — the check behind `/regent:status --drift`:
an archived change whose "Affected Files" a later commit changed **outside the SDD cycle** (no hash recorded in a
`tasks.md`, no ticket key of a change in the subject, no file of `ai/changes/` touched, not a squash of a recorded
commit) may have a main spec that no longer describes the code.

- **Row.** Under the name, `3 commits outside the cycle` (amber); the tooltip says what it means.
- **Side panel.** A **Changed outside the cycle** section on the Overview tab of the archived change: per commit
  its short hash, date and subject (the first 5 `sdd-check.sh stale` lists), then how many more; the full list:
  `/regent:status --drift`.
- **When.** On **full builds only** (a run by hand, `/regent:dashboard`, the `SessionStart` hook): it runs a
  `git log` per archived change and a diff per candidate commit, so it is not constant-time. It runs again when
  `sdd-check.sh`, HEAD or a file under `ai/changes/` changed; a hook tick (`turn`, `tool`) and a `--watch` tick
  keep the last answer, or show none until the first full build. Needs git; no archive, no run.
- The lines are in `data.js` (`stale`), not in `archive/<dir>.js`: the archive part is rebuilt only when the
  archive changed, the answer moves with every commit. A change is matched by its archive directory
  (`sdd-check.sh stale` prints `WARN  2026-11-12-name: …`), so two archived changes of one name keep their own
  lines. A `checks/stale` written before that (lines by name, kept by hook ticks until the next full build — a new
  `sdd-check.sh` runs it again) still maps, by name.

Board-only: `/regent:status --drift` reports the same lines; the board adds no stage, flag or command.

## Insights tab

The history of the project in seven blocks, aggregated in the page (`insights()` in `dashboard-lib.js`) from the
summaries of `data.js` only — no file of a change is loaded, so the tab costs nothing more with a long archive:

| Block | What it shows | From |
|-------|---------------|------|
| Throughput | changes archived per month, stacked by type (feature, bugfix, refactor, other; abandoned apart), every month from the first to the last | `archived`, `type`, `status` |
| Lead time | `Created` → the archive date in days, median and p90 per size and per type, closed changes | `created`, `archived`, `size`, `type` |
| Cost and active time | median and p90 cost, median active time and the total per size; outliers by name — over 2× the median of their size, when the size has at least 3 measured changes | `cost`, `active`, `size` |
| By Regent version | per version and size: changes, median cost, active time and lead time; against the previous version | `regent`, `cost`, `active`, `size` |
| Verification | first-pass rate (one run, PASS, no failed stage), average runs to PASS, the stages that fail most; `/regent:verify` runs per change from usage | `vruns`, `vfail`, `verdict`, `cmdcost` |
| Abandoned | the share of the archive, and per change its date, tasks and reason | `status`, `why` |
| Cost by command | the share of propose / apply / verify / archive (the rest as "other") | `cmdcost` |

- Closed changes (archived, not abandoned) feed lead time, cost and the version comparison. Active changes count
  where their runs already happened: verification (a change with a run) and cost by command.
- Cost comes from `usage.md` of the archive; a change without one uses what the transcripts on this machine still
  hold, like the Archive tab. The tab says so: **estimate, this machine only** — tokens × API prices, not a bill.
  A shared `usage.md` (TRACKED) has no active time; such a change counts for cost only.
- A version is compared with the previous one only for a size where both have at least `INSIGHT_MIN` (5) closed
  changes; a version below that gets its row and "too few to compare". A change measured across versions keeps the
  joined label (`1.4.0/1.5.0`) and is never compared; `?` shows as "unknown".
- Median: the middle value (the mean of the two middles for an even count); p90: nearest rank.
- Charts are inline SVG built by `svgStack`, `svgRangeBar` and `svgShare` in `dashboard-lib.js` — no library, the
  page stays dependency-free and works from `file://`. Each chart has its numbers in a table next to it and a
  native tooltip per mark; the series colors are a fixed categorical order, picked per theme.
- A `verification.md` rewritten instead of appended to keeps only its last run, which flatters the first-pass
  rate; the `/regent:verify` runs from usage are shown beside it. Board-only: `/regent:status` has no insights.

## Specs tab

The main specs of `ai/specs/` — the current state of every requirement — next to the changes that made them,
so a reviewer can see why a requirement reads the way it does without opening the archive:

- **Domains.** One chip per main spec with its number of requirements; the board's "Main specs" list under
  Your move links to the same domains. The URL keeps the domain shown (`#v=specs&s=<domain>`).
- **Requirements.** Per domain the requirements in the order of the spec, with their number of AC; a click opens
  the block of one (Given / When / Then, the AC list, notes) rendered like a file in the panel. Until
  `specs/<domain>.js` is loaded the list comes from the index (`sdd-check.sh index` in `data.js`).
- **Changes per requirement.** Under each requirement a chip per change that touched it — active ones first,
  then archived ones, newest first — with what it did: added, modified or removed (a REQ heading under that
  section of its delta), tasks (a task names the REQ). A click opens the change in the side panel. From the
  `reqs` summary field: no file of a change is loaded.
- **History.** The History table `/regent:archive` writes into the spec, one row per merged or abandoned change:
  date, change (it opens the change when the board knows it), type, description. The retrospective finding
  `/regent:archive` appends to a row (`Retro: …` or `FINDING: …`; `NO FINDINGS` is none) shows apart, marked
  **Finding**; an `ABANDONED` row is marked Abandoned.
- **Pending.** Under the requirements, **Pending** lists the requirements active changes ADD to this domain (a heading
  under ADDED of their delta `specs/<domain>.md`) that its main spec does not hold yet. A row looks like a main-spec
  row: number, title and AC count, and a click opens its block from the delta. The change is named once, in the
  heading ("11 requirements from SHERPA-14911", a click opens the change); only when several changes add pending
  requirements to the domain does each row carry a chip with the change that adds it. A domain only active changes
  name — no main spec yet — gets a chip marked `new`. The counts say which side they are on: the bar reads "1 domain,
  0 requirements, 0 AC in the main specs, 11 pending", the domain header "no main spec yet" next to "11 requirements
  pending (60 AC)" (a domain with a main spec: "5 requirements, 12 AC" next to "2 pending"). Which REQ numbers are
  pending comes from the `reqs` summary field (its delta domains) and the index; the title and AC of each come from
  the delta spec in `active/<dir>.js`, loaded when the domain is shown (rows read "Loading…" until it arrives) and
  read by `parseSpec`, the parser of the main specs (`deltaReqs()`). A REQ number the main spec already holds is no
  pending one (preflight reports the collision).
- **Open in editor.** The header of a domain links its spec file (`ai/specs/<domain>.md`), and an opened requirement
  its heading line, in the editor of the file tabs (`REGENT_BOARD_EDITOR`, the `root` of `data.js`, see
  [Editor, ticket and commit links](#editor-ticket-and-commit-links)). None in a snapshot (no root) or for a domain
  with no main spec yet.
- **Search.** The search box of the header filters the requirements of the domain (number, title, text), the
  pending ones (number, title, change) and the History rows.
- **Cost.** One file per spec, loaded when its domain is shown and again only when its signature in `data.js`
  changes. The `reqs` field is read by the one parser that already reads every file of a change; the index runs
  only when a main spec changed (`checks/index`). The delta domains in `reqs` added 55 bytes to `data.js` of a
  project with 23 active changes (25.9 KB). `reqsOf()` in `dashboard-lib.js` reads the field from the files the
  same way; `dashboard.test.sh` compares the two on every fixture.

Board-only: `/regent:status` has no specs view; the requirements are `sdd-check.sh index` in the terminal.

## Usage metrics

Every change shows what its work cost in Claude Code: the card a chip (`≈ $1.19 · 17m`), the side panel a
**Usage** tab (totals, the [subagent budget](#subagent-budget), the runs, a breakdown by model, effort and agent) and each run on the timeline, the
Archive tab a cost, active time and Regent version per change — to compare changes and framework releases.

`scripts/usage.sh` measures it from Claude Code's session transcripts
(`~/.claude/projects/<project>/<session>.jsonl` and `<session>/subagents/`), one set per directory:

- **Transcripts** — a project has more than one directory of them, all read: its own, one per live git worktree
  (the exact name, so `app-2` is never `app`), and every directory named after a worktree of the
  [autopilot](autopilot.md) — `<AP>/<project>-<checksum of the root>/wt/<worktree>` as Claude Code slugs it
  (`REGENT_AUTOPILOT_HOME`, `CLAUDE_CONFIG_DIR`), which also covers worktrees that are gone, `_archive-<change>`
  and `_triage`. A run from inside a worktree sees the same set (the root is the main worktree). The name of
  a gone worktree, and of its `_archive-<change>`, counts as a change name, so its runs are attributed. One session id in
  several directories is one session, from the newer file.
  `REGENT_TRANSCRIPTS` stays one directory, used exactly — no worktree and no autopilot directory is added.
- **Run** — a `/regent:<command>` whose arguments name a change, plus the session's prompts after it until
  the next `/regent:` command (answers, approvals). When the arguments name no change (`/regent:bugfix
  <description>`), the run belongs to the change directory its Write/Edit/Bash calls touched most; with none,
  it is left out. Subagents count towards the prompt that launched them. A turn opened by a background
  subagent's hand-back belongs to the current run too (its calls, not as a prompt).
- **Regent version** — from the plugin path of the skill the command loaded (`…/regent/<version>/skills/…`);
  when that path has none (a directory marketplace, `--plugin-dir`, a cache directory named after a commit), the
  version the session started with: the `SessionStart` hook `scripts/hooks/run-version.sh` appends
  `<epoch>\t<version>` (`version` of `plugin.json`) at every startup, resume and clear, and a run takes the last
  record at or before its command. A run older than every record of its session (or without its command time)
  and sessions from before the hook stay `?`. With a directory install a version change in the middle of a session shows from the next startup,
  resume or `/clear` — until then the runs carry the version the session started with.
- **Model, effort, agent** — per API call (`model`, `effort` of the call, `agentType` of the subagent).
- **Agent runs** — per run and agent type, the subagent transcripts it used, each once however often it was
  resumed in the run (the [subagent budget](#subagent-budget)).
- **Run end and its agent** — the time of the run's last call and the agent type that made it (`main` for the
  session itself): the live run on the card.
- **Active time** — per prompt, from the prompt to its last call; the time you spent reading in between is not counted.
- **Tokens** — `usage` of every call, deduplicated by `message.id`: input, cache write (5 min / 1 h), cache read, output.
- **Cost** — tokens × the Claude API price list (see [Prices](#prices) below): an API-equivalent estimate. Claude Code
  does not write the billed amount to the transcript (only the statusline gets a session total, live), and on a
  subscription plan there is no per-token bill at all — the number compares changes and releases, it is not an invoice.

The measurement is kept continuously: every board build (the hooks run one after every turn) parses what was
appended to the session transcripts into the board's cache, `~/.cache/regent/boards/<project>-<checksum>/usage-cache/`.
Per session the cache holds the result (`<session>.tsv`) and the state of its parse (`<session>.state`: the
bytes already read of the session transcript and of each subagent's, and what the parser carries from line to
line), so a build reads only the new lines — with the result of a parse from the start. `usage-cache/.version`
names the version of the `.tsv` records: a cache of another version looks at every transcript once, and each
session parsed before writes its `.tsv` again from its state, without reading the transcript again; a session
whose transcript is already gone keeps its old `.tsv`, and what that one cannot tell is marked unknown (`-`),
never 0. A session is parsed
from its start again when its state does not fit its files: a transcript shorter than the part already read,
replaced by another one, or a subagent transcript that is gone. A last line still being written is left for
the next build. A parsed session stays there after Claude Code deletes its transcript (after ~30 days, `cleanupPeriodDays`).
The stamp of the last parse is per directory (`usage-cache/.stamp` for the project's own, `.stamps/<directory>` for the others), so a new
worktree directory is read from its oldest transcript and the listing of one does not stop at another's time; a cache of
another version drops them all.
The cache is per machine and outside the repo. The version records lie next to it,
`~/.cache/regent/versions/<directory>/<session>` (`<directory>`: the name of the transcript directory the session is in),
readable by the user only and written in every project, SDD or not, whatever the `dashboard` option: a few bytes per
session start. At most once a day (the marker `versions/.pruned`) the hook deletes records older than 30 days, then
the empty project directories; a run already parsed keeps its version in the cache, but a session parsed again
from its start after its record was pruned (a transcript kept longer than 30 days) shows `?` again. `/regent:archive` also writes the measurement to `usage.md` in
the change, archived and versioned with it — **only when opted in**: the plugin option `usage_md`, or `REGENT_USAGE_MD=1` (in the shell that
starts Claude Code, or in `env` of `.claude/settings.local.json`). In TRACKED mode it writes `usage.sh --shared`: no
active time and no run start times, which with the commit author would be a per-person work record; the board
then shows no active time for that archived change. LOCAL mode writes the full file and never commits it. A change
without `usage.md` (not opted in, or moved to `ai/changes/archive/` by hand): the board shows its usage from the
cache, and `usage.sh [--shared] <change> > …/usage.md` writes the file later, from the same cache.

Not measured: the autopilot's rework and merge-conflict sessions run no `/regent:` command, so they are no run (as
any session without one); and the runs of a removed worktree whose name Claude Code truncated count for a
change only once the change is on disk in the root or in a live worktree. The autopilot directories are found from the project path as the runner saw it (its logical and physical forms): a runner that reached the project through another symlinked path than the board's writes under a checksum the board does not compute, and those runs are not found — use the same path, or set `REGENT_TRANSCRIPTS`.

Everything runs in bash and awk on local files: it costs no tokens and no plan limit. The only model work is
one short command in `/regent:archive`.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/usage.sh <change>   # the usage.md of a change, to stdout
bash ${CLAUDE_PLUGIN_ROOT}/scripts/usage.sh --shared <change>   # the same without active time and start times
bash ${CLAUDE_PLUGIN_ROOT}/scripts/usage.sh --tsv      # every run, for scripts and spreadsheets
```

### Prices

Prices follow Anthropic's pricing page on their own, with the list in the repo as the safety net:

- [`scripts/pricing.tsv`](../scripts/pricing.tsv) ships with the plugin and always works, offline too.
- [`scripts/pricing-fetch.sh`](../scripts/pricing-fetch.sh) runs in the background at session start, **at most once
  a day**: it downloads the page's markdown (`platform.claude.com/docs/en/about-claude/pricing.md`), reads its
  "Model pricing" table and writes `~/.cache/regent/pricing.tsv`. The page's prices win; a model the page no
  longer lists keeps the shipped price.
- `usage.sh` uses the fetched list when it is at least as new (`as-of`) as the shipped one, else the shipped one.
- Safe by design: the fetch gives up after 10 s, runs apart from the board build and never blocks a session; offline, behind a blocked proxy or
  when the page's table changed its layout, nothing is written and the last good list stays (a table that does
  not parse exactly is rejected whole). `HTTPS_PROXY` / `NO_PROXY` work as for any curl call.
- The plugin option `pricing_fetch` off, or `REGENT_PRICING_FETCH=0`, turns the fetch off (no network from the
  plugin): the shipped list is used.

**Plugin options and variables.** The switches above are plugin options (`userConfig` in `plugin.json`), set when
the plugin is enabled or later in `/config`: `boards_dir`, `dashboard`, `pricing_fetch`, `usage_md`. The matching variable —
`REGENT_BOARDS`, `REGENT_DASHBOARD`, `REGENT_PRICING_FETCH`, `REGENT_USAGE_MD` — still works and, when set, wins. Claude Code passes
options to hooks only, so the SessionStart hook saves them per project in `~/.cache/regent/options/`, where the
scripts a skill runs (`/regent:dashboard`, `/regent:archive`) read them: a `/config` change reaches those with the
next session. The board's own switches are options too, each with the same default and its variable winning when
set: `board_idle` (`REGENT_BOARD_IDLE`, the idle threshold, see [Time on the board](#time-on-the-board)),
`board_branches` (`REGENT_BOARD_BRANCHES`, off: no [changes of other branches](#changes-on-other-branches)),
`board_overlap` (`REGENT_BOARD_OVERLAP`, off: no [overlap](#overlap-on-the-card)), `board_editor`
(`REGENT_BOARD_EDITOR`), `board_ticket_url` (`REGENT_BOARD_TICKET_URL`) and `board_commit_url`
(`REGENT_BOARD_COMMIT_URL`, see [Editor, ticket and commit links](#editor-ticket-and-commit-links)). An empty
variable counts as not set. A project's `.claude/regent.conf` overrides `board_idle`, `board_branches`,
`board_overlap`, `board_ticket_url` and `board_commit_url` (true/false or on/off for the switches), and may only
turn `usage_md` off; `boards_dir`, `board_editor`, `dashboard` and `pricing_fetch` stay personal. Order: the
variable, the project file, the option, the default.
`REGENT_TRANSCRIPTS`, `REGENT_PRICING_URL` and `REGENT_PRICING_CACHE` stay variables only — they
point at one project's transcripts or replace the source in tests, not user preferences.
- A `usage.md` written by `/regent:archive` keeps the prices of its day (`Prices` row), so a later price change
  does not rewrite the history; the board recomputes only active changes and archived ones without `usage.md`.

A model in no list shows its cost as `?`. When prices change, the shipped list is updated in the repo on the next
release, so a machine without network gets them too.

## Tests

- `scripts/tests/dashboard.test.sh` — `dashboard.sh`: the summaries in `data.js`, the files of active and
  archived changes and of the main specs (written only when changed, removed with their change or spec), the
  `reqs` of a delta and of tasks, the changes of other branches and worktrees (which git calls a full build and a
  hook tick make — a tick none — the cache, the switch), preflight (which changes a full build checks, a tick
  none, a moved branch tip and an edited delta), the stale archive (a full build after a commit, a tick none, a
  ticketed commit), the hook builds, the page files copied next to the data (each one the page
  loads, no name declared twice across them), the summary of every fixture against the fields the page derives from its files
  (active changes: the card; archived ones: the Insights fields `vruns`, `vfail`, `cmdcost`),
  and the collector caches: which calls of `sdd-check.sh` a build makes after each kind of change, a stale
  answer in both directions, a damaged cache file, a cached board against one built from nothing, and the overlap counts in `data.js` with their lists in `active/<dir>.js` and `REGENT_BOARD_OVERLAP=0`.
- `scripts/tests/dashboard.test.sh` also covers the home page: two boards built at the same time (a line each,
  no lock or temporary file left), a tick that changes nothing (`index.js` untouched), a changed board (only its
  line), a board directory removed (its line dropped), `--out` inside the project (no index), and the page itself
  (it loads only `dashboard-lib.js`, parses, declares no name of the lib); and the snapshot export (one file with
  every script and data file inlined, read back with Node; a `</script>` in an artifact; the board directory and
  the project unchanged, no temporary directory left; wrong combinations of options); the link fields of `data.js`
  (`root`, `editor`, `tickets`, `commiturl`: defaults, values, refused values, no root in a snapshot; the commit
  address from an ssh and an https remote with credentials — none of them on the board or in a snapshot — a tick
  that reuses the cached address, the override and `none`).
- `scripts/tests/dashboard-autopilot.test.sh` — the [autopilot strip](#autopilot) of `dashboard.sh`: no `autopilot`
  without `ai/autopilot.conf` (a full autopilot home changes nothing; the file removed again gives the same bytes),
  the config, the window, the ledger against both budgets (the secrets file's two budgets, the environment winning),
  the snapshot, the lock, the kill switch, `limit-until`, the last 20 `ticks.log` lines of the project, a line holding
  HTML (data in `data.js`, escaped by the page), the shadow plan (the last window, the next step per issue), an invalid
  config, no `autopilot` in a snapshot, a hook build, a project with `dir = sdd` (`sdd/autopilot.conf` read and named,
  `ai/autopilot.conf` ignored there); no tracker or `claude` call (fakes on PATH), nothing written to the autopilot
  home. The human.tsv part: the rows reach `data.js` as `"human"` (only an `https` url kept), also in a hook build, nothing written, no tracker call.
- `scripts/tests/autopilot-attention.test.sh` and `scripts/tests/regent-version.test.sh` — `human.tsv` (the readers, the writers, the archive MR in review) and the version reader; the `.writer` cases are in `dashboard.test.sh`.
- `scripts/tests/dashboard-lib.test.js` — the page's logic in `templates/dashboard-lib.js`, with fixtures:
  the card from a summary, field parsing, tasks per layer, the over-budget chip of card and panel, verification runs, every stage and flag, health, preflight and the one chip of both, the stale archive, overlap, usage, the full-text search (with the preflight lines),
  the Insights aggregation (median and p90, the minimum for a version comparison, outliers) and its SVG (well-formed, escaped, inside the view box),
  the Specs tab (the index per domain, a main spec's requirements with the line of each heading, AC and History table with its findings, the changes per requirement, the delta domains of `reqs` and `reqsOf`, the pending requirements),
  the ghost cards of other branches (a change here is skipped, one card per change), a project of the home page
  (`projectSummary`: columns, Your move ranked, cost), the editor, ticket and commit links (`editorLink`, `ticketHref`,
  `commitHref`: every editor, a Windows path, encoding, a pattern, key or hash that is refused),
  the autopilot strip (`autopilotState` in the gate's order and against the clock, `autopilotTick`, `autopilotMeter`,
  `autopilotOn`, `autopilotStrip`: escaped, the shadow plan present and absent; `autopilotHuman`, the *human* state, `autopilotYou`, `olderNote`),
  markdown and its HTML escaping, the source lines of its blocks (`md` with a first line, `blockAt`), and what depends on the clock — the live run, the last activity, idle days and the sort, the tab
  title and icon, local time — with the time and the zone given by the test.
- `scripts/tests/usage.test.sh` — `usage.sh`: runs, tokens and cost from fixture transcripts, and the
  incremental parse against a parse from the start (appended lines, a half-written line, a truncated or
  replaced transcript), the Regent version from the skill path or the session's version record.
  It runs under Node 18+ (`node:test`, no packages): `node --test scripts/tests/dashboard-lib.test.js`.
- `scripts/tests/run-version.test.sh` — the `SessionStart` hook `run-version.sh`: one record per start in every
  project, nothing on stdout or stderr, nothing on a bad session id or `plugin.json`, owner-only modes, the
  30-day pruning once a day, its `hooks.json` matcher.

Node is a development dependency of the gate only: `make check` and `make test` run the `.test.js` files when
Node is installed and print a `SKIP` line when it is not. The plugin and the board never need Node — the same
file runs in the browser.

## Limits

- Live only while a Claude Code session of the project runs (the hooks rebuild the board after every turn) or
  autopilot works on it (at most 3 minutes behind).
  Outside a session (edits in the editor, a `git pull`) the board shows the last build — use `--watch` then.
  A headless `claude -p` run ends before its last refresh (Claude Code cancels the `Stop` hook on exit), so
  that run's final turn shows on the next build.
- A tool edit within 20 s of the last build shows when the turn ends, not at once (the `tool` throttle).
- Without git the board has no dates of commits and no "updated" date — the rest works. The same holds for
  changes that are not committed (`ai/changes/` ignored by git, or a change not committed yet); their idle days
  count from the newest file and the last run.
- On Windows (Git Bash) a `--watch` tick takes 1–2 s, independent of the archive size.
- Usage covers only this machine's transcripts; work done elsewhere or in sessions already deleted is missing.
  A prompt unrelated to the change, typed after a `/regent:` command in the same session, counts towards it.
- Transcripts are taken as append-only, as Claude Code writes them: an edit inside the part already parsed
  that keeps the end of that part is not seen until the session is parsed from its start (remove
  `usage-cache/<session>.state`).
- A change without "Affected Files" in `design.md` is compared over the whole repo, so every commit and every
  edit of a tracked file runs its drift again — a fraction of a second per such change (see
  [Collector caches](#collector-caches)), not nothing.
- Health and overlap are as new as the last build: an edit outside a session shows after the next build, like
  everything else.
- Overlap reads the working tree of one branch: a change in flight on another branch or worktree is not compared.
- The collector caches take git at its word: a file marked `assume-unchanged` or `skip-worktree` is not
  seen as modified, by `git status` and so by the cache.
