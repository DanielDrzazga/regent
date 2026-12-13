# /regent:init Step 0.5 — SDD directory, artifact language, TRACKED or LOCAL

The project's settings live in `.claude/regent.conf` (`context/sdd.md` → SDD directory and `.claude/regent.conf`).
This step writes it and chooses the mode; it commits nothing.

## Directory and language

One `AskUserQuestion` call, every time. First option of each = the current value: the project's
`.claude/regent.conf`, else the user's plugin option (`sdd_dir`, `language` — the `SDD directory` and
`Artifact language` lines of `regent-sdd-check status` name the value and its origin), else `ai` / English:
- **SDD directory:** that value / other — a path relative to the project root (`ai`, `.ai`, `docs/sdd`; letters,
  digits, `.` `_` `-`, no `..`, not `.git`). From here on every `ai/` of the skill, `drafts.md` and the prompts is
  `<dir>/`;
- **Artifact language:** that value / the user's language / other (a code like `pt-BR`).

Every `regent:architect` prompt carries `Artifact language: <code>` when not `en` (`context/role.md` → Language)
and `SDD directory: <dir>/` when not `ai`.

Now `Write` `.claude/regent.conf` (before the first `<dir>/docs/.draft`; the scripts and hooks read it):
`# Regent project settings`, `dir=<dir>` and `language=<code>` — **always both**, so the project does not depend on
anyone's plugin options — keeping the other lines of an existing file. `no` in Step 4 removes the file when this
run created it.

## Mode

The test `git check-ignore -q --no-index <dir>/` (`context/sdd.md` → TRACKED and LOCAL mode):
- not ignored (exit 1), `git ls-files <dir>` empty → ask once (`AskUserQuestion`): **"team"** (`<dir>/` and
  `.claude/regent.conf` travel with the MR) / **"only me"** (both stay local, nothing about Regent is committed).
  "only me" → append `/<dir>/` and `/.claude/regent.conf` to the file `git rev-parse --git-path info/exclude`
  prints (never `.gitignore`), re-run the test — exit 0 = LOCAL. `<dir>/` has tracked files → TRACKED, do not ask;
- ignored (exit 0) → say LOCAL is active and why (`git check-ignore -v --no-index <dir>/`); switch to TRACKED only
  as an explicit choice: `!/<dir>/` and `!/.claude/regent.conf` in the **project** `.gitignore` (overrides
  `info/exclude` and `core.excludesfile`; a rule in `info/exclude` → remove those lines instead), re-run the test.

TRACKED and `git check-ignore -q --no-index .claude/regent.conf` exit 0 (e.g. the whole `.claude/` ignored) → the
settings would not reach the team: say so and offer, as an explicit choice, to change the project `.gitignore` —
git cannot re-include a file under an ignored directory, so `.claude/` itself becomes `.claude/*` followed by
`!/.claude/regent.conf`.
