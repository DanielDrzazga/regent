#!/usr/bin/env bash
# autopilot-guard.sh — PreToolUse (Write|Edit|MultiEdit|NotebookEdit) hook: the write scope of an autopilot step.
#
# Active only when REGENT_AUTOPILOT=1 (an unattended session started by scripts/autopilot.sh); otherwise it exits 0
# at once — an interactive session neither pays for it nor is blocked. The runner exports the step and the change:
# REGENT_AUTOPILOT_STEP (propose | apply | verify | rework | sync | archive | triage), REGENT_AUTOPILOT_CHANGE, and REGENT_AUTOPILOT_PROTECTED_PATHS
# (protected_paths of ai/autopilot.conf; unset → the template's default). The table is profile_allows of
# scripts/autopilot/paths.sh — the same one the runner's post-session diff check uses (that check is the guarantee:
# a hook does not see writes made through Bash). Without a step only the rules of every step apply.
# Fires for subagents' calls too.
#
# Input: hook JSON on stdin (jq): tool_input.file_path (tool_input.notebook_path for NotebookEdit), cwd. The path
# is resolved against the worktree root: CLAUDE_PROJECT_DIR, else the git top level of the call's cwd, else cwd.
# Exit code: 0 = allowed (or not an autopilot session, or no path in the input); 2 = blocked — stderr tells the
# model `autopilot: <path> is outside what the <step> step may write — end with NEEDS HUMAN if the change needs it`.
# Usage: registered in the plugin's hooks/hooks.json; by hand: bash autopilot-guard.sh < hook.json

set -u

[ "${REGENT_AUTOPILOT:-}" = 1 ] || exit 0

HERE=$(cd "$(dirname "$0")/.." && pwd)
. "$HERE/autopilot/paths.sh"

block() { echo "autopilot: $1" >&2; exit 2; }

command -v jq >/dev/null 2>&1 || block "jq is missing — the write scope cannot be checked, so no file is written; end with NEEDS HUMAN"
input=$(cat)
path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null)
[ -n "$path" ] || exit 0
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd=$PWD

root=${CLAUDE_PROJECT_DIR:-}
if [ -z "$root" ] || [ ! -d "$root" ]; then
  root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || root=$cwd
fi
case "$path" in /*) abs=$path ;; *) abs="$cwd/$path" ;; esac
# the SDD directory of the worktree (lib/regent-conf.sh; the runner exports REGENT_SDD_DIR, its own resolution)
SD=ai
if [ -f "$HERE/lib/regent-conf.sh" ]; then . "$HERE/lib/regent-conf.sh"; SD=$(conf_dir "$root" 2>/dev/null); fi

step=${REGENT_AUTOPILOT_STEP:-}
change=${REGENT_AUTOPILOT_CHANGE:-}
if [ -n "${REGENT_AUTOPILOT_PROTECTED_PATHS+x}" ]; then
  CFG_PROTECTED_PATHS=$REGENT_AUTOPILOT_PROTECTED_PATHS
else
  . "$HERE/autopilot/config.sh"
  CFG_PROTECTED_PATHS=$(printf '%s\n' "$CONFIG_TABLE" | awk -F '|' '$1 == "protected_paths" { print substr($0, length($1) + length($2) + 3) }')
fi

who="the ${step:-autopilot} step"
[ -n "$step" ] || who="an autopilot session"
if ! rel=$(path_rel "$root" "$abs"); then
  block "$path is outside what $who may write (a path outside the worktree $root) — end with NEEDS HUMAN if the change needs it"
fi
profile_allows "$step" "$change" "$rel" \
  || block "$rel is outside what $who may write ($PROFILE_RULE) — end with NEEDS HUMAN if the change needs it"
exit 0
