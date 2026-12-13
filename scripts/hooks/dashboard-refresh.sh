#!/usr/bin/env bash
# dashboard-refresh.sh — the plugin's hook that keeps the HTML board of an SDD project fresh.
#
# Starts `scripts/dashboard.sh --hook <event>` in the background and returns at once, so Claude Code does not
# wait for the build. Only in an SDD project (<SDD directory>/docs/ — dir in .claude/regent.conf, ai by default — the same
# test as session-context.sh); elsewhere it exits before starting anything — a repo with an unrelated top-level ai/
# package gets no board. The board lies
# at one path per project (~/.cache/regent/boards/<project>-<checksum>/index.html), and every session of the
# project refreshes it: dashboard.sh builds one at a time and throttles "tool" to one build per 20 s.
# When the last session of the project ends, nothing is left running — the board keeps its last state.
# The switch: the plugin option `dashboard` off, or REGENT_DASHBOARD=0 (wins when set), makes the hook exit before
# any work — no build, no price fetch, no file (scripts/lib/regent-options.sh). /regent:dashboard still builds.
#
# Usage (hooks/hooks.json):  bash "${CLAUDE_PLUGIN_ROOT}/scripts/hooks/dashboard-refresh.sh" <start|turn|tool>
#   start — SessionStart   turn — Stop, SubagentStop   tool — PostToolUse (file and shell tools)
# Exit code: always 0. Writes nothing to stdout — a SessionStart hook's stdout goes to the context.

set -u

event=${1:-}
case "$event" in start|turn|tool) ;; *) echo "dashboard-refresh.sh: usage: <start|turn|tool>" >&2; exit 0 ;; esac
# the switch before any work: REGENT_DASHBOARD=0 exits without starting a single process; unset, the option is
# read from the project root (the saved options are per project — regent-options.sh)
[ "${REGENT_DASHBOARD:-}" = 0 ] && exit 0
case "$0" in */*) HERE=${0%/*} ;; *) HERE=. ;; esac
. "$HERE/../lib/regent-options.sh"
ROOT=${CLAUDE_PLUGIN_ROOT:-$(cd "$HERE/../.." && pwd)}
cd "${CLAUDE_PROJECT_DIR:-$PWD}" 2>/dev/null || exit 0
if [ -z "${REGENT_DASHBOARD:-}" ]; then
  on=$(opt_value REGENT_DASHBOARD dashboard)
  [ "${on:-1}" = 0 ] && exit 0
fi
. "$HERE/../lib/regent-conf.sh"
[ -d "$(conf_dir 2>/dev/null)/docs" ] || exit 0

# detached from the hook's stdin/stdout, so the hook ends now and the build carries on. At session start the
# price list is refreshed too (at most once a day, scripts/pricing-fetch.sh) — on its own, so a slow or dead
# network never delays the board; the next build (after the first turn) uses the new prices.
( "$BASH" "$ROOT/scripts/dashboard.sh" --hook "$event" </dev/null >/dev/null 2>&1 & )
[ "$event" = start ] && ( "$BASH" "$ROOT/scripts/pricing-fetch.sh" </dev/null >/dev/null 2>&1 & )
exit 0
