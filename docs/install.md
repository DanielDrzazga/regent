# Install, updates and migration

The shortest install is in the [README](../README.md#install). This page holds the other variants, the team setup,
versions and updates, and the migration from the old `~/.claude` setup.

## Other install variants

Install it in one of two ways — both register a marketplace named `regent`, so use one at a time.

**From a local clone (plugin development).** The installation is a copy of the clone's commit:

```bash
make install-local                 # once per machine, in the clone
git pull && make plugin-update     # after changes land on main
```

Start a new session after installing or updating. In a clone the same steps exist as `make install`
(GitHub) and `make install-local`; `make plugin-reinstall` / `make plugin-reinstall-local` switch between
the two sources. All targets: `make help`.

"source doesn't match its extraKnownMarketplaces entry" when adding means `regent` is still registered
from the other source: run `claude plugin marketplace remove regent` (or `make plugin-reinstall`) first.

Working on the plugin itself: `claude --plugin-dir <regent clone>` loads it straight from the clone
for one session.

## Team setup (per project)

A project declares Regent in its committed `.claude/settings.json`
([`templates/project-settings.json.template`](../templates/project-settings.json.template)) — `/regent:init`
writes it (Step 3.6). Every teammate who trusts the repo folder is then offered the `regent` marketplace
and plugin, so the harness comes with the repo and needs no per-machine instructions. A project
initialized earlier: merge the template into its `.claude/settings.json` by hand.

The template also asks before a force push or `rm -rf` and denies reading `.env*`. These rules are a guard
against accidents, not a security boundary — a different argument order or a command run through another
tool is not caught.

**One source everywhere.** The project entry uses the plain GitHub source
`https://github.com/DanielDrzazga/regent.git`, the same as `make install` — register yours from exactly that.
A user entry from any other source (a local clone, a `#ref`) takes precedence: the project entry is silently
ignored. Symptom: `claude plugin marketplace add` reports "source doesn't match its extraKnownMarketplaces
entry", or `/plugin` → **Marketplaces** shows `regent` from your own source, so teammates and you can run
different code. Fix: `make plugin-reinstall`; use `claude --plugin-dir` for plugin work.

The template also sets `attribution` (no `Co-Authored-By` trailer, no "Generated with" line, no session
link), the same as this repo — git-guard rejects commits with AI attribution, so a fresh clone needs no
manual step.

## Versions

`version` in `.claude-plugin/plugin.json` (SemVer) is the plugin version Claude Code compares on update;
`main` is the release branch: every PR bumps the version and every merge is tagged `v<version>`
(the lint fails on an already released version; on a branch with unreleased CHANGELOG entries it warns). Installs follow `main`; a teammate receives a change
on `claude plugin update`, because the version changed.
Changes per release: [`CHANGELOG.md`](../CHANGELOG.md); procedure: [CONTRIBUTING.md → Releases](../CONTRIBUTING.md#releases).

**Updates are not automatic.** Background auto-update is off by default for a marketplace like this one,
so without it everyone stays on the version they installed — a release on `main` does not reach them
by itself. Either:

- **turn auto-update on once:** in a Claude Code session `/plugin` → **Marketplaces** → `regent` →
  **Enable auto-update**, or
- **update by hand after a release:** `make plugin-update` in a clone, or
  `claude plugin marketplace update regent && claude plugin update regent@regent`, then a new session.

An admin can turn it on for everyone with `"autoUpdate": true` on the `regent` entry in managed settings.
Check where you stand with `make plugin-status`: it shows the installed plugin and the latest release
tag on GitHub.

## What the plugin registers

Skills and agents get the `regent:` prefix (`/regent:propose`, `regent:architect`). Skills call
scripts via `${CLAUDE_PLUGIN_ROOT}/scripts/…` — Claude Code substitutes the plugin directory in the content
of skills and agents.

The plugin registers hooks (`hooks/hooks.json`): the `context/` context in the session and subagents, git-guard
in projects with `ai/docs/`, a copy of the statusline to a fixed path
([`docs/statusline.md`](statusline.md)), and in SDD projects (`ai/docs/`) a background refresh of the HTML board
after every turn ([`docs/dashboard.md`](dashboard.md)).

## Migrating from the `~/.claude` setup

Earlier versions of this repo were installed into `~/.claude` (`CLAUDE.md`, `commands/*-sdd.md`,
`agents/`, `templates/`, `scripts/`). The plugin replaces that layout.

1. **Do not `git pull` in `~/.claude`** if you cloned this repo there directly. The pull deletes
   your global `CLAUDE.md` and `commands/` and drops the whitelist `.gitignore`, so private data
   (`history.jsonl`, `projects/`, `settings.json`) shows up as untracked files. Detach the clone first:
   `mv ~/.claude/.git ~/claude-sdd-framework.git.bak`.
2. Back up and remove the old framework files from `~/.claude`: `commands/*-sdd.md`, the SDD agents in
   `agents/`, `templates/`, `scripts/` and the SDD part of `CLAUDE.md`. Otherwise the old commands and
   agents keep loading next to the plugin.
3. Install the plugin as described above (from GitHub, or from a clone outside `~/.claude`).
4. Commands map one to one: the old `/<name>-sdd` is now `/regent:<name>` (e.g. `/regent:propose`).
