# sdd-check — deterministic artifact validation

`scripts/sdd-check.sh` checks the SDD artifacts in a project **with a script, not the model**. Counting
checkboxes, comparing REQ numbers and AC sets is work in which the model makes mistakes and pays
for it in tokens — the script does it repeatably in a fraction of a second.

The script is **read-only**: it writes nothing, it only reports — except for the `renumber` mode, which
renumbers a requirement in the files of one change. The framework's commands call it
at gates; you can also run it yourself, in the project's root directory:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh <mode> [arguments]
```

The same as a command: `regent-sdd-check <mode> [arguments]` — the plugin's `bin/` is on the Bash tool's `PATH`
while the plugin is enabled. In a project's CI, run `<plugin clone>/bin/regent-sdd-check change <name>` (or symlink
it onto `PATH`); it finds the plugin through its own location and passes the exit code through.

## Modes

| Mode | What it checks | Who calls it |
|------|-------------|----------|
| `change <name>` | Status in proposal.md; TRACKED mode and `Status: Approved`: every artifact of the change (proposal, design, tasks, delta, verification) is tracked by git — an untracked one is an ERROR; delta: only ADDED/MODIFIED/REMOVED/INVARIANTS/Notes sections, every REQ has AC, REMOVED has a Reason, no placeholders, a refactor has INV; tasks: checkboxes, IDs, REQ/AC references, `verification:`, coverage of every AC by a task, no push/MR task (that comes after `/regent:verify`), no branch-creation task (that is before `/regent:apply`) | `/regent:propose` 3a, `/regent:apply` Step 0 and 4.5, `/regent:verify` Step 0, `/regent:archive` Step 1 |
| `preflight <name>` | delta against `ai/specs/`: the ADDED number is free (also against other active changes and the default branch's main specs; the same ADDED in another branch's delta → WARN), MODIFIED/REMOVED points to an existing REQ, MODIFIED does not lose AC from the main spec, no duplicate REQs in main specs | `/regent:propose` 3a, `/regent:archive` Step 0, `scripts/dashboard.sh` (preflight on the card) |
| `postmerge <name>` | main specs after merge: no delta headings and no Was/Removed AC lines, no duplicate REQs, the AC set of every REQ = the set from the delta | `/regent:archive` after Step 2 |
| `drift <name>` | whether the files from "Affected Files" changed since the `Commit HEAD` from verification.md (no "Affected Files": the whole repo except `ai/`; every candidate is compared by blob id, all of them in two git processes); ERROR when `Verdict: PASS` and a table row still has 🔴 / ❌ (rows keyed by their first cell, a later re-verify row overrides an earlier one) | `/regent:archive` Step 0, `/regent:status` |
| `drift-key [<name>]` | no check — prints what the "changed since verification" lines of `drift` are computed from, for a caller that caches them: with a name the verified commit, the "Affected Files" paths, the tree diff from that commit to HEAD (blob ids), the modified tracked files under the paths and their content, a `gone <path>` line per file deleted since verification (`nocompare` when drift cannot compare); without a name the repo root, HEAD and every modified tracked file with its content. Always exit code 0, no `RESULT:` line | `scripts/dashboard.sh` (drift cache) |
| `overlap` | active changes that touch the same thing — a WARN per change and other change, `ai/changes/<a>: overlaps <b> — <what they share>`: a path of "Affected Files" in both `design.md` (the same path, a directory and a path under it, a `*`/`?` pattern and a path it matches as a git pathspec; a bare file name also stands for `*/name`; two different patterns are not compared) or a REQ / INV number of the same domain in both deltas (REQ under ADDED/MODIFIED/REMOVED; the shared INV numbers of a domain as one item, `INV-1…3/5 in <domain>`); a line reference after a path (`src/x.ts:57`) is dropped. Archived changes are not compared. Never an ERROR | `scripts/dashboard.sh` (overlap on the card) |
| `diff <name> [base]` | facts for review: removed tests, added `.skip/.only/xit`, tests with fewer assertions, files outside "Affected Files"; after merges of the base branch only the branch's own files (`INFO  base merges: <n> …`) | `/regent:verify` before Stages 2-4 |
| `recheck <name>` | what a repeated verify has to look at: the files changed since the `Commit HEAD` of the last round (uncommitted ones too, `ai/` left out), `scope: narrow — review git diff <commit>` or `scope: full — <reasons>` (the delta spec or design.md changed, a file outside "Affected Files", a merge since, the commit not in this branch, over 12 files or 300 lines), and `security: keep` (its last row is green and only tests or documents changed) or `security: run — <reason>` | `/regent:verify` Step 0 of a re-run |
| `next-req` | the next free REQ number (max from `ai/specs/`, active changes, the archive, deltas and main specs on all local and remote branches + 1) | `/regent:propose` Step 2 |
| `renumber <name> <REQ> [REQ-new]` | **the only mode that writes**: renumbers an ADDED requirement in all files of the change (delta, tasks, verification, proposal); without the third argument it takes `next-req` | `/regent:archive` Step 0 on a number collision |
| `status` | the project's Regent version (`version=` in `.claude/regent.conf`, written by `/regent:init`), SDD directory and artifact language, each with its origin (`.claude/regent.conf`, a plugin option, `REGENT_*`, default; `dir=` → `ai` by default, an invalid value → a WARN and `ai`) and artifact language (`language=`, `en` by default; an invalid value → a WARN and `en`): missing or older than the running plugin → an INFO naming the plugin's `CHANGELOG.md` and how to acknowledge the upgrade (apply the migration notes, set `version=<plugin version>`, TRACKED: commit it); newer than the plugin → a WARN to update the plugin. `ai/docs/.draft` present → a WARN about unaccepted `/regent:init` drafts. Then one line per active change: Status, tasks x/y, verification verdict | `/regent:status` |
| `index` | requirements index: `domain: REQ-NNN title (AC: n)` — a map of `ai/specs/` without reading whole files | `regent:spec-writer` (via the prompt from `/regent:propose`) |
| `tasks <name>` | the task records of tasks.md, one per line: `state <TAB> ID <TAB> group <TAB> text` (state `TODO`, `DONE`, `BADBOX`, `NOBOX`), code blocks skipped — the parser the other modes use, for scripts; no `RESULT` line | `scripts/autopilot.sh` (the `[DB]` park rule) |
| `stale` | files from "Affected Files" of archived changes, later changed outside the SDD cycle (a cycle commit = a hash in tasks.md, the ticket key from the proposal in the subject — survives a squash — or it touches `ai/changes/`); a WARN per commit (the first 5 per change, then `… and N more commits outside the cycle`) names the archive directory: `WARN  2026-11-12-login: 1a2b3c4d 2026-11-20 hotfix — change files touched outside the SDD cycle` | `/regent:status --drift`, `scripts/dashboard.sh` (archive tab) |

## Output

```
ERROR ai/changes/x/specs/auth.md:14 REQ-001/AC-2 is in the main spec but not in the MODIFIED block …
WARN  ai/changes/x/tasks.md:9 T-04 without verification:
INFO  tasks.md: 2/5 done
RESULT: ERROR (errors=1 warnings=1)
```

Exit code: `0` — no ERROR, `1` — there are ERRORs, `2` — invalid usage. **ERROR** breaks the artifact
contract (the merge would lose data, the format is unreadable for the next commands). **WARN** is a
signal for a decision — the command that calls the script says what to do with it. **INFO** is a fact.

## Formats the script relies on

- Requirement: `### REQ-NNN: Name`; AC under it: `- AC-n: …` (a legacy `- [ ] AC-n` checkbox parses too) (format: `templates/spec-template.md`).
- Removing AC in MODIFIED: `**Removed AC:** AC-3 — reason`; AC copied without changes: the suffix `(unchanged)`
  at the end of the line (skipped in AC coverage by tasks, forbidden in the main spec).
- Task: `- [ ] T-NN: [TAG] description — REQ-NNN/AC-n — files: … — verification: …` (format: `agents/spec-writer.md`);
  a list `REQ-001/AC-1, AC-3`, a range `REQ-001/AC-1..3`, a whole requirement `REQ-001`, a refactor `INV-1`.
- `**Removed AC:**` on one line (`AC-3 — reason`) or with a bullet list below it.
- `####` headings under a REQ (e.g. scenarios) do not end the REQ block; `#`–`###` do.
- Status: a row `| Status | Approved |` or a line `Status: Approved`.
- Verification: the first lines `Verdict: PASS` and `Commit HEAD: <hash>` in verification.md — the top header, which
  describes the latest round (the `## Run 1` and `## Re-verify N` sections below it carry each round's own).
- Project settings: the project's `.claude/regent.conf` — `key=value` lines, `#` comments, spaces around `=`
  allowed; unknown keys are ignored and a missing file reads as empty. Keys: `dir` — the SDD directory every
  path of this script starts with (missing → the `sdd_dir` plugin option, else `ai`; `REGENT_SDD_DIR` wins over
  both; a relative path of letters, digits, `.` `_` `-` segments
  without `..` or `.git`, e.g. `docs/sdd`; any other value → `ai` and a warning in `status`): not `ai` → the
  session hook adds `SDD directory: <dir>/` to the session and to `regent:` subagents, and `ai/` in this page
  means `<dir>/`; `version` (`status`); `protect_default_branch` = `on`
  (default, also when missing) / `off` — read by the `git-guard` hook, not by this script: `off` lets a non-force
  push to the default branch through; `language` — the artifact language, a code like `pl` or `pt-BR` (missing → the
  `language` plugin option, else `en`; `REGENT_LANGUAGE` wins over both; any other value → `en` and a warning): not `en` → the session hook adds `Artifact language: <code>`
  to the session and to `regent:` subagents (`context/role.md` → Language). Changing it later = editing the file;
  existing artifacts are not translated. Read from disk in both modes.

### Structural tokens — English in every artifact language

The prose of artifacts follows `language`; these tokens never do, because this script, `scripts/dashboard.sh`
and the board page (`templates/dashboard-lib.js`) match them literally (the legacy Polish alternatives above aside):

- Headings: `## ADDED` / `MODIFIED` / `REMOVED` / `INVARIANTS` / `Notes` (delta sections), `### REQ-NNN:`,
  `Affected Files` (design.md), `### Summary` and `### What is the problem?` (proposal, dashboard card),
  `## Setup` (tasks without a REQ).
- IDs: `REQ-NNN`, `AC-n`, `INV-n`, `T-NN`; the task tags `[BE]` / `[FE]` / `[DB]`.
- Bold markers: `**Removed AC:**`, `**Was:**`, `**Reason:**`; the AC suffix `(unchanged)`.
- Fields (`| Field | value |` or `Field: value`): `Status`, `Type`, `Ticket`, `Created` (proposal); `Verdict`,
  `Commit HEAD`, `Date` (verification); `Total: N tasks | Size: S/M/L` (tasks).
- Values: Status `Draft` / `Approved` / `Rejected` / `Abandoned`; Verdict `PASS` / `FAIL`; stage table
  `| # | Stage | Status |` with `PASS` / `WARN` / `FAIL` / `BLOCK` / `N/A` or ✅ / ⚠️ / 🟡 / ❌ / 🔴.
- Task syntax: `- [ ]` / `- [x]`, `files:`, `verification:`, `tests:`, `no REQ:`, the trace
  `✅ (commit: <hash> · tests: …)`.
- Placeholders the script rejects: `REQ-XXX`, `{{NAME}}`, `[Name]`, `[testable criterion]` and the other template brackets.

`Given` / `When` / `Then` in AC are not parsed, but stay English with the template's other keywords.
- Task trace after the commit: `✅ (commit: <hash> · tests: AC-1 → file › test; …)` (`/regent:apply` 4c) —
  this is the main link between commits and the cycle. The `diff` base is determined in order:
  the oldest commit touching the change directory → the oldest hash from tasks.md → merge-base with the main
  branch. When the branch merged the base since that base (`git rev-list --first-parent --merges`), the list keeps
  only the branch's own files — those its first-parent commits changed (a merge only with what its resolution
  changed, the combined diff), plus the uncommitted and untracked ones — and prints `INFO  base merges: <n> since the
  comparison base — files only the merged side changed are left out`: the base's files and its removed tests are not
  the change's. Without merges the output is unchanged. `stale` treats a commit as a cycle commit by its hash, the
  ticket key in the subject (whole word), touching `ai/changes/`, or by file contents equal to the recorded commit
  (squash).

Code blocks and HTML comments are skipped — instructions from templates are not content.

## TRACKED and LOCAL mode

The script uses the same test as the skills (`context/sdd.md`): `git check-ignore -q --no-index ai/` →
exit 1 = TRACKED, exit 0 = LOCAL. Only `change` depends on it (the untracked-artifact ERROR, TRACKED only).
In LOCAL mode nothing under `ai/` exists on any ref, so the cross-branch number checks of `next-req` and
`preflight` find nothing and the working tree decides; `diff` takes its base from the hashes in tasks.md
(no commit touches the change directory); `drift`, `status` and `index` read files only.

## Tests

```bash
bash scripts/tests/sdd-check.test.sh     # fixtures in a temporary directory; framework-lint.sh runs them too
```

The script targets bash 3.2 (the default on macOS) and POSIX awk — no associative arrays in bash
and no gawk extensions.
