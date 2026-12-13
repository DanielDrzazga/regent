#!/usr/bin/env bash
# autopilot-audit.sh — async PostToolUse / PostToolUseFailure hook (all tools): the audit log of an autopilot session.
#
# Active only when REGENT_AUTOPILOT=1 (an unattended session started by scripts/autopilot.sh); otherwise it exits 0
# at once. Appends one JSON line per tool call to REGENT_AUTOPILOT_AUDIT (step.sh exports
# <worktree>/.autopilot/audit.jsonl); without it to <worktree>/.autopilot/audit.jsonl when that directory exists
# (worktree: CLAUDE_PROJECT_DIR, else the git top level of the call's cwd). Fields: ts, step
# (REGENT_AUTOPILOT_STEP), session_id, agent (agent_type of a subagent's call, else main), tool, input (a summary,
# masked by audit_mask of scripts/autopilot/audit.sh, at most 300 characters), ok (false for PostToolUseFailure).
# Fires for subagents' calls too. Never writes to stdout.
#
# Input: hook JSON on stdin (jq): tool_name, tool_input, session_id, agent_type, cwd, hook_event_name.
# Exit code: always 0 — the audit never blocks a call.
# Usage: registered in the plugin's hooks/hooks.json; by hand: bash autopilot-audit.sh < hook.json

set -u

[ "${REGENT_AUTOPILOT:-}" = 1 ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

HERE=$(cd "$(dirname "$0")/.." && pwd)
. "$HERE/autopilot/audit.sh"

input=$(cat)
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd=$PWD
root=${CLAUDE_PROJECT_DIR:-}
[ -n "$root" ] || root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || root=""
[ -n "$root" ] || root=$cwd

log=${REGENT_AUTOPILOT_AUDIT:-}
if [ -z "$log" ]; then
  [ -d "$root/.autopilot" ] || exit 0
  log="$root/.autopilot/$AUDIT_LOG_NAME"
fi

# the summary of the input: a path relative to the worktree, the command, the subagent type, …
summary=$(printf '%s' "$input" | jq -r --arg root "$root/" '
  .tool_name as $t | (.tool_input // {}) as $i
  | (if $t == "Bash" then $i.command
     elif $t == "Task" or $t == "Agent" then ($i.subagent_type // "general-purpose")
     else ($i.file_path // $i.notebook_path // $i.pattern // $i.path // $i.url // $i.skill // $i.query // "") end)
  | (. // "") | tostring
  | if startswith($root) then ltrimstr($root) else . end' 2>/dev/null) || exit 0

line=$(printf '%s' "$input" | jq -c --arg s "$(printf '%s' "$summary" | audit_mask)" \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg step "${REGENT_AUTOPILOT_STEP:-}" '
  {ts: $ts, step: $step, session_id: (.session_id // ""), agent: (.agent_type // "main"),
   tool: (.tool_name // ""), input: $s[0:300], ok: (.hook_event_name != "PostToolUseFailure")}' 2>/dev/null) || exit 0
[ -n "$line" ] || exit 0
mkdir -p "$(dirname "$log")" 2>/dev/null
printf '%s\n' "$line" >> "$log" 2>/dev/null
exit 0
