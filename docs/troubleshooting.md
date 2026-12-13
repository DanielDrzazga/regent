# Troubleshooting

Symptom → cause → fix. Each entry names the file its fix comes from.

## A commit is rejected: "SDD git-guard: …"

**Cause.** In a project with `ai/docs/` the plugin's PreToolUse hook blocks:
- staging everything — `git add .` / `-A` / `--all` / `-u` (and `git stage`, `git add *`, `..`, `:/`), `git commit -a`;
- skipping the hooks — `--no-verify`, `git commit -n`, `-c core.hooksPath=…`, `git config core.hooksPath …`;
- AI attribution in a commit or PR text — `Co-Authored-By` with Claude/Anthropic, "Generated with Claude…",
  `noreply@anthropic.com`, a `claude.ai/code/session` link;
- force pushes — `git push --force` / `-f` / `+refspec` anywhere; `--force-with-lease` / `--force-if-includes`
  only to the default branch (`main`, `master`, the branch `origin/HEAD` names);
- a push to the default branch — `git push origin main`, or `git push` with no refspec while on it.

**Fix** (the hook prints the same advice after `Instead:`):
- stage a list of specific files: `git add src/a.ts tests/a.test.ts`;
- fix the reason the pre-commit hook fails instead of skipping it — a commit without tests breaks the SDD rule;
- remove the attribution lines from the message. To stop Claude Code adding them, set
  `"attribution": { "commit": "", "pr": "", "sessionUrl": false }` — in a TRACKED project the committed
  `.claude/settings.json` from `/regent:init` already does; otherwise see [getting-started.md](getting-started.md) step 2;
- after a rebase of a change branch push with `--force-with-lease` (your permission rules ask first); push the change
  branch and open an MR instead of pushing to the default branch. A project that pushes to the default branch on
  purpose sets `protect_default_branch=off` in `.claude/regent.conf` (a non-force push then passes; force stays blocked).

Source: [`scripts/hooks/git-guard.sh`](../scripts/hooks/git-guard.sh) (header and messages),
[`context/sdd.md`](../context/sdd.md) → Commit.

## `ai/` is ignored although the team wants it in the repo

**Cause.** `git check-ignore -q --no-index ai/` exits 0, so Regent runs in LOCAL mode: nothing under `ai/` is
committed. The rule may come from a global gitignore (`core.excludesfile`), `.git/info/exclude` or a `.gitignore`.

**Fix.** Find the rule: `git check-ignore -v --no-index ai/`. Re-run `/regent:init` — Step 0.5 reports LOCAL and
offers the switch to TRACKED as an explicit choice: `!/ai/` in the **project** `.gitignore` (it overrides
`info/exclude` and `core.excludesfile`); when the rule is the `/ai/` line in `info/exclude`, that line is
removed instead. Then the test is run again.

Source: [`skills/init/SKILL.md`](../skills/init/SKILL.md) → Step 0.5, [`context/sdd.md`](../context/sdd.md) → TRACKED and LOCAL mode.

## The usage limit hit in the middle of `/regent:apply`

**Cause.** The session stopped mid-task. A task is checked off in `tasks.md` only after its commit (`/regent:apply` 4c),
so the files on disk show how far it got.

**Fix.** After the limit resets, start a new session and run `/regent:status`. Step 3.7 ("Where am I?") reads the
state from disk:
- some tasks `[x]` → `/regent:apply {name} --tasks {first unchecked}`;
- for the first unchecked task it checks two states:
  - a commit after the last recorded one touches the task's files → the commit succeeded, the trace is missing:
    append ✅ (commit: … · tests: …) instead of repeating the task;
  - uncommitted changes in files from Affected Files (`git status`) → work in progress: finish the task
    (tests green) and commit, instead of starting over.

Source: [`skills/status/SKILL.md`](../skills/status/SKILL.md) → Step 3.7,
[`skills/apply/SKILL.md`](../skills/apply/SKILL.md) (`--tasks`, step 4c).

## "source doesn't match its extraKnownMarketplaces entry"

**Cause.** `regent` is registered from another source than the project entry (
`https://github.com/DanielDrzazga/regent.git`) — a local clone or a `#ref`. A user entry from another
source takes precedence and the project entry is silently ignored; `/plugin` → **Marketplaces** shows `regent`
from your own source.

**Fix.** `make plugin-reinstall`, or `claude plugin marketplace remove regent` first and
add it again from GitHub. For plugin work use `claude --plugin-dir`.

Source: [install.md → Team setup](install.md#team-setup-per-project), [install.md → Other install variants](install.md#other-install-variants).

## The status line shows "jq not found"

**Cause.** `scripts/statusline.sh` needs `jq`; without it it prints that one line and exits 0.

**Fix.** Install `jq` (`brew install jq` / `apt install jq`) and start a new session.

Source: [`scripts/statusline.sh`](../scripts/statusline.sh), [statusline.md](statusline.md).
