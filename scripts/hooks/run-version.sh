#!/usr/bin/env bash
# run-version.sh — the plugin's SessionStart hook: records the Regent version a session runs with.
#
# The board takes a run's Regent version from the skill's plugin path (…/regent/<version>/skills/…). A directory
# marketplace, --plugin-dir or a cache directory named after a commit holds no version there, so this hook
# appends one line "<epoch>\t<version>" (plugin.json "version") to
#   ~/.cache/regent/versions/<project>/<session_id>
# on startup, resume and clear (not compact: the matcher in hooks/hooks.json). usage.sh reads it when the path has
# no version: per run the last record at or before the run's command (none: unknown, "?"). <project> is the key
# of Claude Code's transcript directory (proj_key, lib/regent-options.sh). Every project gets it, SDD or not, whatever the
# `dashboard` option: a few bytes per session. Files and directories are readable by the user only.
# At most once a day (the .pruned marker) records older than 30 days are deleted, then empty project directories.
# A version change in the middle of a session (a directory install) shows from the next startup, resume or clear.
#
# Usage (hooks/hooks.json):  bash "${CLAUDE_PLUGIN_ROOT}/scripts/hooks/run-version.sh"
# Input: hook JSON on stdin (session_id). Exit code: always 0.
# Prints nothing, on stdout or stderr, whatever happens — a SessionStart hook's stdout goes to the context.

set -u
exec >/dev/null 2>&1
trap 'exit 0' EXIT

[ -t 0 ] && exit 0
in=""
# the whole JSON (read returns 1 at the end of input — expected)
IFS= read -r -d '' in
re='"session_id"[[:space:]]*:[[:space:]]*"([^"]*)"'
[[ $in =~ $re ]] || exit 0
sid=${BASH_REMATCH[1]}
re='^[A-Za-z0-9-]{1,64}$'
[[ $sid =~ $re ]] || exit 0

case "$0" in */*) HERE=${0%/*} ;; *) HERE=. ;; esac
ROOT=${CLAUDE_PLUGIN_ROOT:-$(cd "$HERE/../.." && pwd)}
# the first "version" line of plugin.json, as framework-lint.sh reads it
ver=""
re='^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"([^"]*)"'
while IFS= read -r l || [ -n "$l" ]; do
  if [[ $l =~ $re ]]; then ver=${BASH_REMATCH[1]}; break; fi
done < "$ROOT/.claude-plugin/plugin.json"
re='^[0-9A-Za-z.+-]{1,40}$'
[[ $ver =~ $re ]] || exit 0

. "$HERE/../lib/regent-options.sh" || exit 0
cd "${CLAUDE_PROJECT_DIR:-$PWD}" || exit 0
key=$(proj_key)
[ -n "$key" ] || exit 0
now=$(date +%s)
case "$now" in ''|*[!0-9]*) exit 0 ;; esac

umask 077
V=${HOME:-/tmp}/.cache/regent/versions
[ -d "$V/$key" ] || mkdir -p "$V/$key" || exit 0
printf '%s\t%s\n' "$now" "$ver" >> "$V/$key/$sid"

# after the append: a resumed session keeps its earlier records (the append made its file new)
m=$V/.pruned
if [ ! -f "$m" ] || [ -n "$(find "$m" -mtime +0)" ]; then
  touch "$m"
  find "$V" -type f -mtime +30 ! -name .pruned -delete
  find "$V" -mindepth 1 -type d -empty -delete
fi
exit 0
