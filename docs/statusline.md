# Statusline — context counter

A bar at the bottom of the terminal showing live how much context the session takes up. Long sessions
use the most tokens (especially subagent ones), and without an indicator you cannot see when
the context has grown enough that it is worth running `/clear`. The statusline makes it visible.

Script: [`scripts/statusline.sh`](../scripts/statusline.sh).

## What it looks like

```
Opus ctx 12% (1k/200k)  tokens 2k (with cache 7k) $0.50                  ← green, calm
Opus ctx 55% (111k/200k) ⚠ watch tokens 180k (with cache 2.4M) $1.10     ← yellow
Opus ctx 77% (156k/200k) ⛔ time to /clear tokens 310k (with cache 4.1M) $2.20 ← red
```

The first line is what the script prints for the fixture in
[`scripts/tests/statusline.test.sh`](../scripts/tests/statusline.test.sh) (the test checks it).

It shows: the model (with the effort level when known), the window percentage, the tokens currently in
the window / the window size, the threshold label, the session's token total from the transcript
(new tokens, and including cache reads) and the session cost.

## Installation

Requires `jq` (without it the bar shows one line, "jq not found") and the `regent` plugin enabled. The plugin's `SessionStart` hook
([`scripts/hooks/sync-bin.sh`](../scripts/hooks/sync-bin.sh)) copies the script to a fixed path
in the plugin data that survives updates — the plugin directory in the cache changes with every version,
so `statusLine` cannot point at it directly:

```
~/.claude/plugins/data/regent-regent/bin/statusline.sh
```

Add the entry to `~/.claude/settings.json` once per machine (a plugin cannot set the main
session's `statusLine`):

```json
{
  "statusLine": {
    "type": "command",
    "command": "bash \"$HOME/.claude/plugins/data/regent-regent/bin/statusline.sh\""
  }
}
```

The data directory is named `<plugin>-<marketplace>`: `regent-regent` for the `regent` marketplace. A plugin installed
from another marketplace syncs its own directory (e.g. `regent-regent-autopilot`), so point `statusLine` at the copy of
the plugin you have enabled — a copy left by a disabled one is never updated and lacks newer features such as the
rate-limit snapshot below.

The same directory holds `session-tokens.sh` — the session's token usage per prompt:
`bash ~/.claude/plugins/data/regent-regent/bin/session-tokens.sh`.

The statusline refreshes after every assistant response and after `/compact`.

## Thresholds

The label is computed from the tokens **currently in the context window**
(`total_input_tokens + total_output_tokens`, from the most recent API response — not a session sum).
Each threshold is the **lower** of an absolute value and a share of the window size:

| Threshold | Value | 200k window | 1M window | Color, label |
|-----------|-------|-------------|-----------|--------------|
| below `watch` | — | < 100k | < 150k | green, none |
| `watch` | min(150k, 50% of the window) | 100k | 150k | yellow, `⚠ watch` |
| `time to /clear` | min(250k, 75% of the window) | 150k | 250k | red, `⛔ time to /clear` |

**Why both:** in a 1M window (`opus[1m]`) a percentage warns far too late — 80% of a million is 800k
tokens, the context is already very expensive — so the absolute values win there. In a 200k window the
absolute 250k would never be reached, so the share of the window wins. When the window size is unknown
(`context_window_size` missing or 0), only the absolute values apply. To tune them, edit `WARN` / `CLEAR`
(absolute) or the `/ 2` and `* 3 / 4` shares in the script.

## Where it gets the data

- **The stdin JSON** Claude Code passes ([status line docs](https://code.claude.com/docs/en/statusline)):
  `model.display_name`, `context_window.*` (`used_percentage`, `total_input_tokens`,
  `total_output_tokens`, `context_window_size`) and `cost.total_cost_usd`. The docs describe
  `total_*` as the tokens currently in the window from the most recent API response, so the warning
  follows the live window: after `/compact` it drops with the next response. The effort level comes
  from the JSON, else `CLAUDE_EFFORT`, else `~/.claude/settings.json`.
- **The session transcript** (`transcript_path`, plus the session's `subagents/*.jsonl`): the
  `tokens … (with cache …)` part is the session's cumulative total, deduplicated by `message.id` —
  new tokens (input + cache write + output) and the same including cache reads. Claude Code does not
  pass that total, so the script parses the transcript: `grep '"usage"'` piped to `jq`.

**Cost of parsing.** On a long session the transcript and subagent files reach tens of MB, and the
status line runs after every assistant response. So the result is cached in
`~/.cache/regent/statusline/<session>` (created under `umask 077`, readable only by you) together with
the files' sizes; the transcript is re-parsed only when one of them grew. A session's first count also
removes the caches of sessions idle for over a week. Per-prompt detail: `session-tokens.sh`.

## Rate-limit snapshot

When the stdin JSON carries `rate_limits` (subscribers, after the session's first API response), the script
also writes them to `~/.cache/regent/limits.json` (`REGENT_LIMITS_FILE` overrides the path):
`{"written": <epoch>, "five_hour": {"used_percentage": n, "resets_at": n}, "seven_day": {…}}` — a window absent
from the input is absent from the file; input without `rate_limits` leaves the file as it is. One `jq` call and a
temp file + `mv`: the line and the exit code do not change. [Autopilot](autopilot.md#limits) reads the file to
know how much of the 5-hour and weekly limits is used.

## Limitation

It is an indicator, not an automaton — it does not stop work or run `/clear` for you.
You make the decision to clear the context yourself. It is, however, the only place
in Claude Code that knows the actual number of context tokens (hooks do not
receive it), so it is entirely sufficient for deliberately keeping an eye on cost.
