# regent-options.sh — the plugin options (plugin.json → userConfig) and their per-project overrides, sourced by the
# scripts (no process of its own).
#
# Claude Code exports an option as CLAUDE_PLUGIN_OPTION_<KEY> to hook processes only — a script a skill runs
# through the Bash tool does not get it. So the SessionStart hook sync-bin.sh saves this project's options with
# opt_save, and opt_value reads, first non-empty wins:
#   1. the REGENT_* variable (the user's shell)
#   2. the project's .claude/regent.conf (PROJECT_CONF) — only for the keys of OPT_PROJECT; usage_md only to turn it
#      off (it is a per-person work record, so a project file never turns it on for someone)
#   3. CLAUDE_PLUGIN_OPTION_<KEY> (a hook process)      4. the file opt_save wrote (a Bash-tool run)
#   5. nothing — the caller's default applies
# The plugin options are the user's defaults for every project; .claude/regent.conf holds what belongs to the
# project (the ticket and commit addresses, the board's thresholds). Personal keys (boards_dir, board_editor,
# dashboard, pricing_fetch) are never read from the project file — a tracked file would impose them on the team.
# Both files are data: key=value lines read with awk, never sourced or eval'ed — a value comes back byte for byte.
# Booleans (true/false, on/off, 1/0) come back as 1/0, the REGENT_* convention. A /config change reaches Bash-tool
# runs with the next session start.
#
#   opt_value <REGENT_VAR> <key>   prints the effective value (or nothing); exit 0 — run in the project root
#   opt_plugin <key>               layers 3 and 4 only: the user's plugin option for this project (or nothing)
#   kv_read <file> <key>           the value of key in a key=value file (# comments, blank lines and spaces around =
#                                  skipped, CRLF tolerated, the first occurrence wins); nothing when absent
#   opt_save                       run in the project root: writes its file, or removes it when no option is set
#   proj_key                       prints the key of the current directory (Claude Code's transcript directory name)
# Source it relative to the caller:  . "$HERE/lib/regent-options.sh"

PROJECT_CONF=.claude/regent.conf
OPT_PROJECT="board_idle board_branches board_overlap board_ticket_url board_commit_url usage_md"
OPT_KEYS="boards_dir dashboard pricing_fetch usage_md board_idle board_branches board_overlap board_editor board_ticket_url board_commit_url sdd_dir language"

# The key of the current directory as Claude Code names a project's transcript directory: the path with every
# non-alphanumeric character a "-" (on Windows the path is C:\... — `pwd -W` in Git Bash). usage.sh (the
# transcript directory), opt_file and the SessionStart hook run-version.sh use it alike.
proj_key() { (pwd -W 2>/dev/null || pwd) | sed 's/[^A-Za-z0-9]/-/g'; }

# one file per project, named like Claude Code's transcript directory
opt_file() {
  printf '%s/.cache/regent/options/%s.env\n' "${HOME:-/tmp}" "$(proj_key)"
}

opt_env() { printf 'CLAUDE_PLUGIN_OPTION_%s' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"; }

kv_read() {
  [ -f "$1" ] || return 0
  awk -v k="$2" '
    { sub(/\r$/, "") }
    /^[ \t]*(#|$)/ { next }
    { i = index($0, "="); if (i == 0) next
      key = substr($0, 1, i - 1); v = substr($0, i + 1)
      gsub(/^[ \t]+|[ \t]+$/, "", key); gsub(/^[ \t]+|[ \t]+$/, "", v)
      if (key == k) { print v; exit } }' "$1"
}

opt_bool() {
  case "$1" in
    true|on|1) echo 1 ;;
    false|off|0) echo 0 ;;
    *) printf '%s\n' "$1" ;;
  esac
}

opt_plugin() {
  local v e f
  e=$(opt_env "$1"); v=${!e:-}
  if [ -z "$v" ]; then
    f=$(opt_file)
    [ -f "$f" ] && v=$(awk -v k="$1" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$f")
  fi
  [ -n "$v" ] && opt_bool "$v"
  return 0
}

opt_value() {
  local v
  v=${!1:-}
  if [ -n "$v" ]; then printf '%s\n' "$v"; return 0; fi
  case " $OPT_PROJECT " in *" $2 "*)
    v=$(kv_read "$PROJECT_CONF" "$2")
    [ -n "$v" ] && v=$(opt_bool "$v")
    # usage_md: the project may only turn it off
    [ "$2" = usage_md ] && [ "$v" != 0 ] && v=""
    if [ -n "$v" ]; then printf '%s\n' "$v"; return 0; fi ;;
  esac
  opt_plugin "$2"
}

opt_save() (
  # a subshell: the umask stays here — directory 700, file 600, readable by the user only
  umask 077
  f=$(opt_file)
  mkdir -p "${f%/*}" 2>/dev/null || exit 0
  chmod 700 "${f%/*}" 2>/dev/null
  for k in $OPT_KEYS; do
    e=$(opt_env "$k"); v=$(printf '%s' "${!e:-}" | tr -d '\r\n')
    [ -n "$v" ] && printf '%s=%s\n' "$k" "$v"
  done > "$f.tmp.$$"
  if [ -s "$f.tmp.$$" ]; then mv -f "$f.tmp.$$" "$f"; else rm -f "$f.tmp.$$" "$f"; fi
  exit 0
)
