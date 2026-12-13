---
description: Open the HTML kanban board of the SDD cycle — every change by stage (propose → apply → verify → archive) with what waits on you, tasks, verification, usage and files; the plugin's hooks keep it fresh
disable-model-invocation: true
allowed-tools: Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh:*)
---

# /regent:dashboard — Kanban board of the SDD cycle

**Goal:** Open the project's HTML board in the browser: one card per change in `ai/changes/`, a column per
cycle stage, what waits on the user on top, details of every change in a side panel.

```
/regent:dashboard        # build the board now and open it in the browser
```

The board needs no command to stay current: in an SDD project (`ai/docs/`), the plugin's hooks rebuild it in the
background when a session starts, after every turn and subagent, and at most every 20 s while tools write
(`scripts/hooks/dashboard-refresh.sh`). It lives at one path per project, so a browser tab left open follows
the work of every session of the project; when they all end, the board keeps its last state.

---

## Agent (delegation)

No delegation — the script does the whole job. It runs in the main session.

---

## Step 1: Build and open the board

Requires `ai/` in the project root — without it → `/regent:init` first.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh --open
```

## Step 2: Report

```
Board: {path from the "Board:" line}
It refreshes by itself while you work in Claude Code in this project; keep the tab open.
```

The **Board** tab: changes in the columns of "Where am I?" (`/regent:status` Step 3.7) under **Your move**;
the **Archive** tab: closed changes; a change's panel: tasks, verification, Claude Code usage, files.

All projects at once: the home page `index.html` next to the boards (by default `~/.cache/regent/boards/index.html`).
A one-file snapshot to attach to an MR, on request: `bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh --export <file>`.

---

## IMPORTANT Rules

- ❌ The board is read-only for the project: the script writes only to its board directory
  (`~/.cache/regent/boards/<project>-<checksum>/`) and the home page of all boards above it — no file of the
  project changes
