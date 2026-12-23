#!/usr/bin/env bash
# session-context.sh — the plugin's SessionStart / SubagentStart hook: injects one context/ file.
#
# A plugin does not load CLAUDE.md, so rules reach the context through hooks. One file per
# call: Claude Code truncates a single hook's output to 10,000 characters.
#   session  — plain stdout (Claude Code adds it to the session context)
#   subagent — JSON hookSpecificOutput.additionalContext, only for the plugin's own agents (agent_type
#              regent:*); built-in (general-purpose, Explore, Plan) and other agents get nothing
#   always   — always;  sdd — only in an SDD project (<SDD directory>/docs/ exists in the project root; the SDD
#              directory is dir in .claude/regent.conf, ai by default — lib/regent-conf.sh)
#   autopilot — session only, in an SDD project, only when REGENT_AUTOPILOT=1 (scripts/autopilot.sh sets it for
#              its claude -p step); after autopilot.md (not after autopilot-steps.md, the step rules that follow it)
#              adds the line "Autopilot parameters: autonomy=<spec|mr> max_size=<S|M|L>" from REGENT_AUTOPILOT_AUTONOMY (anything but mr → spec) and REGENT_AUTOPILOT_MAX_SIZE (invalid → S).
#              An unset REGENT_AUTOPILOT* falls back to EVAL_REGENT_AUTOPILOT*: `claude plugin eval` passes only
#              EVAL_* keys from case.yaml to the session (docs/evals.md → Unattended cases).
# hooks/hooks.json uses sdd and autopilot only: nothing is injected outside an SDD project. The session gets role.md,
# sdd.md, sdd-map.md, subagent.md (and autopilot.md, autopilot-steps.md, unattended); a regent: subagent gets
# subagent.md only. With subagent.md come the lines "SDD directory: <dir>/ …" when .claude/regent.conf sets a valid
# dir other than ai, and "Artifact language: <code> …" when it sets a valid language other than en; for a regent:
# subagent of an unattended session (REGENT_AUTOPILOT=1) also the "Unattended session" line — one simple command per
# Bash call: a subagent does not get autopilot.md, and its denied calls are the session's.
#
# Usage (hooks/hooks.json):  bash "${CLAUDE_PLUGIN_ROOT}/scripts/hooks/session-context.sh" <session|subagent> <always|sdd> <file>
#   e.g. session-context.sh session sdd role.md
# Input: hook JSON on stdin (subagent: the agent_type field). Exit code: always 0 — missing context
# must not block the session; wrong usage → message on stderr.

set -u

ROOT=${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}
case "$0" in */*) _here=${0%/*} ;; *) _here=. ;; esac
PROJECT=${CLAUDE_PROJECT_DIR:-$PWD}
event=${1:-}; scope=${2:-}; file=${3:-}

usage() { echo "session-context.sh: $1 — usage: <session|subagent> <always|sdd|autopilot> <file>" >&2; exit 0; }
case "$event" in session|subagent) ;; *) usage "unknown event '$event'" ;; esac
case "$scope" in always|sdd|autopilot) ;; *) usage "unknown scope '$scope'" ;; esac
# subagents keep their own contract (context/subagent.md): they never ask, so they need no unattended rules
[ "$scope" = autopilot ] && [ "$event" != session ] && usage "scope autopilot is for the session event only"
case "$file" in ''|*/*) usage "a context/ file name without a path" ;; esac
src="$ROOT/context/$file"
[ -f "$src" ] || usage "missing $src"

SD=ai
if [ -f "$_here/../lib/regent-conf.sh" ]; then
  # shellcheck source=../lib/regent-conf.sh
  . "$_here/../lib/regent-conf.sh"
  SD=$(conf_dir "$PROJECT" 2>/dev/null)
fi
[ "$scope" != always ] && [ ! -d "$PROJECT/$SD/docs" ] && exit 0
[ "$scope" = autopilot ] && [ "${REGENT_AUTOPILOT-${EVAL_REGENT_AUTOPILOT:-}}" != 1 ] && exit 0

# The injected text: the file with ${CLAUDE_PLUGIN_ROOT} replaced by the plugin root (the model cannot
# expand it), then any generated lines (one printf per line — add new ones here).
content() {
  R=$ROOT LC_ALL=C awk 'BEGIN { v = "${CLAUDE_PLUGIN_ROOT}"; r = ENVIRON["R"] }
    { o = ""; while ((i = index($0, v)) > 0) { o = o substr($0, 1, i - 1) r; $0 = substr($0, i + length(v)) } print o $0 }' "$src"
  # once per session (with sdd.md), only while /regent:init drafts are unaccepted
  if [ "$event" = session ] && [ "$file" = sdd.md ] && [ -f "$PROJECT/$SD/docs/.draft" ]; then
    printf '%s\n' "$SD/docs/ holds unaccepted init drafts — run /regent:init to review or discard"
  fi
  # with subagent.md (session and regent: subagents), only for a valid dir other than ai / language other than en
  if [ "$file" = subagent.md ] && [ -f "$_here/../lib/regent-conf.sh" ]; then
    [ "$SD" = ai ] || printf '%s\n' "SDD directory: $SD/ — every ai/ path in Regent's instructions means $SD/ (see \"SDD directory\" in the rules)."
    lang=$(conf_language "$PROJECT")
    [ "$lang" = en ] || printf '%s\n' "Artifact language: $lang — see the \"Language\" rule."
  fi
  if [ "$event" = subagent ] && [ "$file" = subagent.md ] && [ "${REGENT_AUTOPILOT-${EVAL_REGENT_AUTOPILOT:-}}" = 1 ]; then
    printf '%s\n' "Unattended session: only listed commands are allowed, and each is matched on its own. Run one simple command per Bash call — no ;, &&, |, loops, \$(…), variables or \"cd … &&\" — with paths from the working directory. Look at files with Read, Grep and Glob (several calls in one turn), not with cat, sed or find. A denied call concerns only that command: use an allowed one."
  fi
  # scope autopilot: the step's parameters, validated — context/autopilot.md reads them from this line (once: with
  # autopilot.md only)
  if [ "$scope" = autopilot ] && [ "$file" = autopilot.md ]; then
    a=${REGENT_AUTOPILOT_AUTONOMY-${EVAL_REGENT_AUTOPILOT_AUTONOMY:-}}; [ "$a" = mr ] || a=spec
    m=${REGENT_AUTOPILOT_MAX_SIZE-${EVAL_REGENT_AUTOPILOT_MAX_SIZE:-}}
    case "$m" in S|M|L) ;; *) m=S ;; esac
    printf '%s\n' "Autopilot parameters: autonomy=$a max_size=$m"
  fi
}

if [ "$event" = session ]; then
  content
  exit 0
fi

# subagent: agent_type from the hook JSON without jq (first value of the key); plugin agents are regent:<name>.
agent=$(cat | LC_ALL=C sed -n 's/.*"agent_type"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
case "$agent" in regent:*) ;; *) exit 0 ;; esac

# Content as a JSON string: \ → \\, " → \", tab → \t, CR removed, lines joined with \n.
TAB=$(printf '\t')
printf '{"hookSpecificOutput":{"hookEventName":"SubagentStart","additionalContext":"'
content | LC_ALL=C sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/$TAB/\\\\t/g" -e "s/$(printf '\r')//g" \
  | LC_ALL=C awk 'BEGIN { nl = sprintf("%c", 92) "n" } { if (NR > 1) printf "%s", nl; printf "%s", $0 }'
printf '"}}\n'
exit 0
