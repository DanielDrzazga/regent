# /regent:propose — resume an existing change (Step 0)

Read only when `ai/changes/{name}/` already exists.

**Existing `ai/changes/{name}/` (resume after an interruption)** — facts from `sdd-check.sh change {name}` (missing
files, `Status`). Branch on what is on disk; do not repeat the interview — its decisions are in proposal.md:

| On disk for `{name}` | Continue at |
|---|---|
| no directory | the normal flow (the conflict check in Step 0, then Step 1) |
| proposal.md + specs/, no design.md | Step 2 point 2 (architect), then a new spec-writer run for tasks.md (no agentId to resume) |
| all four artifacts, `Status: Draft` | Step 2.5 → 3a → 3b (the approval gate) |
| `Status: Approved` | STOP: "{name} is already approved → /regent:apply {name}" |
| `Status: Rejected` | ask (`AskUserQuestion`): revise it (`Status: Draft`, then 3c `revise`) / start over (delete the directory after the user confirms, Step 1 — never committed: propose and bugfix commit only on `approve`, so a plain delete in both modes) |

Another partial state (design.md without tasks.md) → continue from the first missing artifact in Step 2's order.
Check first: `Origin: hotfix` in proposal.md (a stub `/regent:hotfix` committed) → it belongs to `/regent:bugfix {name}`: STOP and point there.
