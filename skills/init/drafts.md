# /regent:init — unaccepted drafts (`ai/docs/.draft`)

The marker says `ai/docs/` holds drafts nobody has accepted yet. `/regent:status` and the session context
show a WARN while it exists. It is never committed.

**Create — before the first delegation** (main session): list the files already under `ai/docs/`
(`find ai/docs -type f`) and write them to `ai/docs/.draft`, one path per line. Nothing there → an empty
marker (fresh project). Listed paths = accepted docs from an earlier init (a confirmed re-init).

**`yes`** → `rm -f ai/docs/.draft` before anything else in Step 4.

**`no`** → remove the files the report lists as created, then `rm -f ai/docs/.draft`, then the empty
directories left under `ai/docs/`.

**Interrupted init (Step 0 finds the marker)** — ask once (`AskUserQuestion`):

- **review now** → Step 0.5 (mode), then Step 4; the report is the files under `ai/docs/`, marking those
  the marker lists as "existed before — possibly overwritten by this run".
- **discard**:
  - empty marker (fresh project) → remove `ai/docs/` entirely (`rm -rf ai/docs` — asks for permission);
  - marker lists files (re-init) → remove every file under `ai/docs/` the marker does NOT list, then
    `rm -f ai/docs/.draft`. Say that the listed files keep whatever content the interrupted run wrote:
    TRACKED → `git restore ai/docs` brings back the committed versions; LOCAL → they cannot be restored.

  Then continue from Step 0.5.
