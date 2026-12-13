# Dashboard — design system

The look of the board (`templates/dashboard.html` and its views) and of the home page across projects
(`templates/dashboard-index.html`). What the board shows and does is [dashboard.md](dashboard.md); this file is
how it looks and why. A change of the page's look starts here: hold the tokens, the scale and the components
below, or change them here first.

## Direction

**Who.** A backend developer or tech lead running the SDD cycle with Claude Code, glancing at a pinned tab
between sessions. Two questions: *where is each change*, *what waits on me*. Five minutes ago they approved a
proposal; five minutes from now they paste the next `/regent:` command.

**Feel.** The regent's register: a ledger kept on someone's behalf. Quiet paper, iron-gall ink, ruled lines, a
seal on what needs the owner's hand. Dense like a ledger, never loud; the one strong color is the seal.

| | |
|---|---|
| **Domain** | the regent (governs on behalf of the owner), the register / ledger, proposals and approvals, the seal, the docket, the SDD cycle Propose → Apply → Verify → Archive, inspection stamps of the nine verification stages, the archive as bound volumes, REQ numbers and deltas |
| **Color world** | ledger paper, iron-gall ink (blue-black), ruled-line blue, the seal's violet (the color of sovereigns), stamp green, ochre, the reviewer's red pencil, graphite |
| **Signature** | the **cycle rail**: the stages strung on one line of numbered nodes — the bands of the board, the cycle in the side panel, the stage columns of the home page; and the **seal**: violet marks the docket, the ribbon on a card, the node of a stage with something waiting, the dot of the tab icon |
| **Rejected defaults** | kanban columns of equal width → one band per stage on the rail, each band giving its cards the full width; a yellow call-out banner for "Your move" → a docket beside the register; one sans for everything → a book serif for the register's titles, the system sans for the work, monospace for commands, hashes and IDs; shadows and rounded "cards everywhere" → borders only, hairline rules |
| **Direction** | a register on ledger paper: the headline sentence answers "what waits on me", the docket keeps it at hand, the rail shows where each change stands |

The page stays dependency-free and offline (`file://`): no web font, no library. The typefaces are system
stacks chosen for the role, not for availability.

## Layout

- **Masthead** (leaf surface, one rule under it): the mark and `REGENT / project` with the branch as a mono tag;
  search and theme on the right; the summary sentence as the headline (serif 22 px, the waiting count in seal
  violet) with the data stamp; the four views as underline tabs on the rule.
- **Autopilot strip** (Board tab, only with `ai/autopilot.conf`): one leaf sheet above the desk, across it — the
  state node, the state, the two meters, the last tick; the shadow plan under a dashed rule. ≤ 1100 px: the state
  above meters | last tick; ≤ 640 px: one column.
- **Desk** (Board tab): `minmax(280px, 330px) | 1fr`, 32 px apart.
  - **Rail** (left): *Your move* — the docket — then *Main specs*.
  - **Register** (right): the search count, one band per stage, *On other branches* last.
  - No docket and no specs: the register alone (`.desk.solo`).
  - ≤ 1100 px: one column, the docket above the register in a row layout (change · reason · command · Copy);
    ≤ 640 px: the docket stacks, the rail line of the bands hides, cards one per row.
- **Band** (a stage): a 26 px node on a 2 px rail line, the stage name (serif 17), its count (mono), its note
  (serif italic) and *sort by idle* at the end; the cards in `repeat(auto-fill, minmax(248px, 1fr))`, 10 px gap.
  An empty stage keeps its place as one line, *No changes*. Changes of other branches hang off the rail on a
  dotted line, on a hatched hollow node.
- **Side panel**: a sheet from the right over a scrim (`min(--drawer-w, 100vw)`, 780 px by default, resizable).
- Gutters: `max(16px, safe-area)` on both sides; no horizontal page scroll down to 400 px (wide tables scroll
  inside their own frame).

## Tokens

Defined on `:root`, redefined for dark under `prefers-color-scheme` and `[data-theme="dark"]`. Same names in
both pages (the home page carries the subset it uses).

| Token | Light | Dark | Role |
|-------|-------|------|------|
| `--paper` | `#f5f4ef` | `#13121a` | the canvas |
| `--leaf` | `#ffffff` | `#1b1a24` | cards, sheets, the masthead, the panel |
| `--well` | `#ecebe5` | `#24222f` | inset: commands, inputs, code, tracks |
| `--rule` / `-soft` / `-strong` | ink at 12 / 7 / 24 % | white-violet at 10 / 6 / 20 % | borders: standard, row separators, emphasis (rail, nodes) |
| `--ink` … `--ink-4` | `#1d1b2c` `#464458` `#636176` `#8b899a` | `#ecebf3` `#c0bece` `#9a98ad` `#737186` | text: primary, secondary, metadata, muted |
| `--seal` (+ `-wash`, `-rule`) | `#5b3aa6` | `#b9a3f3` | **only** what waits on you |
| `--ruled` (+ `-wash`, `-rule`) | `#2c5aa8` | `#8db0f1` | what moves: progress, the current step, a live run, links, focus, search hits |
| `--stamp` (+ `-wash`) | `#22764a` | `#6fc793` | done, PASS, verified |
| `--ochre` (+ `-wash`) | `#935f08` | `#e2a94f` | warnings, overlap, idle, over budget |
| `--redpencil` (+ `-wash`) | `#b3261e` | `#f17f74` | errors, FAIL, rejected |
| `--k1` … `--k4` | `#2f66c0` `#d4602f` `#1f9a6c` `#c58f06` | `#4a83e0` `#dc6a3a` `#23a676` `#c99212` | Insights series in a fixed order; abandoned / other take `--ink-4` |

Color discipline: about 60 % paper, 30 % ink and rules, 10 % color. Seal violet never means anything but
"yours"; the series colors never use violet.

## Type

| Role | Stack | Use |
|------|-------|-----|
| `--serif` | Iowan Old Style, Charter, Sitka Text, Cambria, ui-serif, Georgia | the register: headline sentence, stage names, section and panel titles, month rows, rendered markdown headings |
| `--sans` | -apple-system, BlinkMacSystemFont, Segoe UI Variable Text, Segoe UI, system-ui | the work: names, text, tables |
| `--mono` | ui-monospace, SF Mono, Cascadia Mono, Menlo, Consolas | commands, hashes, file:line, REQ IDs, counts in tabs and bands, the data stamp |

Scale (≈1.2, dense): `--t-cap 11 · --t-meta 12 · --t-body 13 · --t-lead 15 · --t-h 17 · --t-title 22 ·
--t-figure 26`. Hierarchy comes from weight and ink level before size: a card's name 14/600 `--ink`, its meta
12/400 `--ink-3`, its signals 12 with 600 only for counts of errors and warnings. Labels of tables and the
`REGENT` mark are 11 px uppercase, tracked .05–.14 em. Every changing number is `tabular-nums`.

## Depth, space, radius

- **Depth: borders only.** Surfaces differ by a few points of lightness (paper → leaf → well); edges are
  low-opacity rules. No shadows: the side panel is set apart by the scrim and its rule; selection is a 1 px
  inset ring in ruled blue.
- **Space:** 4 px base. Micro 4–8 (icon gaps, chips), component 10–12 (card padding 11/12, card gap 7), section
  22–32 (between bands, rail sections), area 24 (main top padding) and 56 (bottom).
- **Radius:** `--r-tag 3` (stamps, tags, branch), `--r-ctl 6` (buttons, inputs, commands), `--r-leaf 8` (cards),
  `--r-sheet 12` (tables, Insights sheets, the requirements list).

## Components

| Component | Measurements |
|-----------|--------------|
| Card | leaf, 1 px `--rule`, radius 8, padding 11/12, gap 7; flag line 12/600 with a 7 px diamond; name 14/600; progress 3 px; nine stage marks 5×12 px, 2 px apart; meta line and a signal line (top rule) separated by middots |
| Seal ribbon | 9×14 px at the top right of a card that waits on you, in the color of its kind (seal / ochre / red pencil), the card's border tinted to match |
| Docket row | 7 px dot of its kind at the left; name 13/600; reason 12 (the verb 600 in its kind's color); the command on the well, mono 11; Copy |
| Stage node | 26 px circle: hollow (empty), ink (has changes), seal (something waits); the rail 2 px `--rule` |
| Autopilot strip | leaf, 1 px `--rule`, radius 8, padding 14/18; a 26 px state node like a stage node — ruled ring (working; the live-run pulse while a tick runs), hollow (waiting), ochre (limits), red pencil with a square (stopped), hatched like the hollow leaves of other branches (shadow); "Autopilot" serif 17 with the state 400 in its color; meters 4 px on the well, ruled, ochre from 80 %, red pencil when spent; the ticks.log lines folded, mono 11 on the well; the shadow plan under a 1 px dashed `--rule-strong` (dashed = what would happen), numbered only where the order is the ticks' order. Never seal violet: autopilot is not "yours" |
| Autopilot tag | after a card's name: mono 11 in `--ruled` on `--ruled-wash`, 1 px `--ruled-rule`, radius 3 |
| Stamp (`.pill`) | 10.5/18 px, 600, uppercase, tracked .05 em, radius 3, 1 px border in the color at 35 %, its wash behind |
| Buttons (Copy, Close, theme, filters) | leaf, 1 px `--rule`, radius 6; Copy 11 px with a hit area extended by 6 px; press `scale(.97)` |
| Filter chips (archive types, spec domains, timeline kinds) | radius 6, padding 4/10; on: ink fill, paper text |
| Search | 32 px, well fill, a magnifier at 9 px, focus: leaf fill and a ruled border |
| View and panel tabs | underline 2 px ink on the rule; file tabs in mono |
| Panel cycle | six steps on a 2 px line, 12 px nodes: past ink, current ruled with a 3 px wash halo, future hollow |
| "What waits" in the panel | a sheet in the wash of its kind (seal / ochre / red pencil), title in its color |
| Timeline | 9 px dots on a 1 px line: ok stamp, failed red pencil, yours seal with a halo, commit ruled ring |
| Usage figures | tiles on hairlines, value 17/600, the cost tile 26 px on paper |
| Archive ledger | uppercase 11 px heads, month rows in serif 15, dates in mono, a selected row in ruled wash |
| Insights sheet | leaf, radius 12, padding 16/20, serif title 17 |

## States and motion

- Hover: border to `--rule-strong` or text to `--ink`; links underline from a 34 % rule to full color.
- Focus: 2 px `--ruled` outline, 2 px offset, on every control, card and row.
- Motion: the panel slides 240 ms `cubic-bezier(.23, 1, .32, 1)`, the scrim fades 200 ms; hover color 120 ms;
  press 100 ms. Nothing animates on a render or a poll; the only loop is the pulse of a live run.
  `prefers-reduced-motion` drops the transitions, the press and the pulse.
- Data states: *Loading…* in serif italic; notices (no data, files incomplete, no archive, no specs) on a leaf
  sheet; empty stage *No changes*.

## UI inventory

What the page offered before the redesign, each checked after it (same text, titles, links and data attributes in
Chrome for every route and interaction listed, `dashboard.test.sh` and `dashboard-lib.test.js` unchanged and green).

**Header.** ✓ project name · ✓ branch tag (hidden without one) · ✓ Board / Archive (count) / Insights / Specs
(count) · ✓ search box (summary fields from 1 character, files from 2) · ✓ theme Auto → Light → Dark,
remembered · ✓ summary sentence (active, waiting, tasks, cost; "No active changes…" with the command) · ✓ data
stamp with its dot, stale when `data.js` fails, "Snapshot of …" in a snapshot.

**Tab and routes.** ✓ title `(n) Regent board · project` · ✓ favicon with a dot when something waits (now ink
and seal violet) · ✓ `#v=archive|insights|specs`, `#v=specs&s=<domain>`, `#c=active/<dir>`,
`#c=archive/<dir>`, `&f=<tab>` · ✓ hashchange.

**Board.** ✓ search status line (loading, hit count, no hit) · ✓ "Also search the archive (N changes)" /
"Show the archive hits" · ✓ Your move: ranked, name opens the panel, reason, command, Copy → Copied · ✓ five
stages with number, name, count, note, `running`, *sort by idle* / *by idle time* (remembered per lane) ·
✓ empty stage *No changes* · ✓ card: flag, live run (command, minutes, agent; tooltip), name, summary, progress
and layers, verification run and nine stage marks with tooltips, type · size · ticket (link) · day, health / draft
chip with tooltip, overlap with tooltip, idle (warn from the threshold) with tooltip, cost and active time,
over budget with tooltip, next command with Copy (when not waiting), search hits (file:line, marked term, more
lines; a click opens the file at its line) · ✓ selected card · ✓ keyboard: Tab, Enter / Space opens · ✓ On other
branches: name, branch (worktree, more), status, tasks, tooltip, read-only · ✓ Main specs: domain, requirements,
AC; opens the Specs tab.

**Archive.** ✓ type / abandoned filters with counts · ✓ "N of M archived changes, newest first" · ✓ archive
search status and progress · ✓ month rows · ✓ date, name, summary, changed-outside-the-cycle line with tooltip,
hits · ✓ type, ticket link, tasks and size, verdict / Abandoned, took, active, cost (tooltip when from the
transcripts), Regent · ✓ empty columns dropped · ✓ Show N more · ✓ no-archive notice · ✓ narrow: secondary
columns hidden.

**Insights.** ✓ caveat line · ✓ Throughput legend, stacked chart with tooltips, folded table, undated note ·
✓ Lead time KPI, tables with range bars · ✓ Cost and active time table, range bars, outliers · ✓ By Regent
version · ✓ Verification figures and stage table · ✓ Abandoned list · ✓ Cost by command legend, share bar,
table, other · ✓ empty notices.

**Specs.** ✓ domain filters with counts, `new` domains with tooltip · ✓ domain header: name, path, counts,
loading / error, Open in editor · ✓ requirements: ID, title, AC, expand / collapse (`aria-expanded`), body with
Open in editor at its line, change chips (active first, kinds, tooltip, open the panel) · ✓ Pending ·
✓ History table: change link, type, Abandoned, Finding · ✓ search filters requirements, pending and history.

**Side panel.** ✓ loading and load-error states · ✓ flag, name, Close, Escape, scrim click · ✓ type, ticket
link, status, last activity and idle, path · ✓ tabs Overview / Usage / files (ordered), remembered in the hash,
scroll kept on refresh · ✓ resize handle: drag, arrows (Shift for 120 px), Home, double-click, remembered ·
✓ Overview: cycle (6 steps, current marked), what waits (reason, command, Copy) or Next step, Health (draft
note, errors first, 10 then folded, file links to tabs), Preflight, Changed outside the cycle, Overlap (opens the
other change), Cycle time bars and dates, Timeline (kind filters with counts, Show N earlier, commit links),
Tasks (groups, IDs, tags, REQs, commit links), Verification runs (verdict stamp, date, stages, Not rerun) ·
✓ Usage: figures, Subagent budget (note, warnings, table), Runs, By model, note · ✓ file tab: Open in editor,
rendered markdown with source lines, jump highlight.

**Home page.** ✓ summary sentence and read stamp · ✓ Your move across projects: project, change (link to its
board at the change), reason, command, Copy · ✓ Projects: name (link), branch, path, a count per stage (now with
the rail's numbered nodes), waiting, tasks, archived, cost (active / all, tooltip), updated; loading and missing
`data.js` rows · ✓ title and favicon dot · ✓ notices.

Changed on purpose, information kept: the stages are bands on the cycle rail instead of columns; Your move and
Main specs moved beside the stages; the card's single meta line is two (what the change is, what to look at),
separated by middots instead of commas; the stamps are uppercase. Nothing was added or removed.
