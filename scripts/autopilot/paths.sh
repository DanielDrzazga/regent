#!/usr/bin/env bash
# paths.sh — what an autopilot step may write: glob matching and the step profiles (docs/autopilot.md#permissions).
#
# Sourced by scripts/autopilot.sh (step.sh's judge checks the session's diff with it) and by
# scripts/hooks/autopilot-guard.sh (the PreToolUse hook); not run on its own. One implementation for both layers.
# Paths are '/'-separated and relative to the worktree root.
#
# Functions:
#   path_norm <path>          the path without `.` and empty segments, `..` resolved; returns 1 when a relative
#                             path climbs above its start
#   path_rel <root> <path>    <path> (absolute, or relative to <root>) relative to <root>, normalized, through the
#                             physical directories (a symlinked root or parent counts as the place it points to);
#                             returns 1 when it is not inside <root>
#   path_matches <path> <globs>   0 when <path> matches one of the comma-separated globs; PATH_GLOB = the glob
#   protected_pathspecs       protected_paths as git pathspecs, one per line: a glob with `/` → `:(glob)<glob>`, one
#                             without → `:(glob)**/<glob>` (the file name at any depth, as profile_allows matches it)
#   profile_allows <step> <change> <path>
#                             0 when <step> may write <path>; else 1 and PROFILE_RULE says which rule refuses it.
#                             Every step: `.autopilot/` is read-only, protected_paths never writable, a path outside
#                             the worktree never allowed. propose, rework (the planning session of a review round —
#                             the propose profile, tasks.md included): ai/changes/<change>/ only. apply: everything but
#                             another change's ai/changes/<name>/ and ai/specs/; sync (the session that resolves a
#                             merge conflict with the base branch) and dependency-update (the idle chore, no change)
#                             as apply; archive (/regent:archive: after the merge on a branch from the base, or with
#                             archive = in-mr on the change branch before the MR):
#                             ai/specs/ and ai/changes/. verify: ai/changes/<change>/
#                             verification.md and tasks.md (/regent:verify sends fixes to /regent:apply as a
#                             `## Fixes (round N)` task group). triage: nothing. An empty step: only the every-step rules.
# Globs: `**` any number of segments (none too: `**/m/**` matches `m/x`), `*` any run of characters within one
#   segment (dotfiles included), `?` one character; a glob without `/` matches the file name at any depth
#   (`.env*` matches `api/.env.local`), a glob with `/` matches from the worktree root.
# Environment: CFG_PROTECTED_PATHS — protected_paths of ai/autopilot.conf (config.sh; the hook takes it from
#   REGENT_AUTOPILOT_PROTECTED_PATHS).

path_norm() {
  printf '%s\n' "$1" | awk '
    { p = $0; abs = (substr(p, 1, 1) == "/"); n = split(p, a, "/"); k = 0; up = 0
      for (i = 1; i <= n; i++) {
        s = a[i]
        if (s == "" || s == ".") continue
        if (s == "..") { if (k > 0) k--; else if (!abs) up = 1; continue }
        o[++k] = s
      }
      out = abs ? "/" : ""
      for (i = 1; i <= k; i++) out = out (i > 1 ? "/" : "") o[i]
      if (up) exit 1
      print out; exit 0 }'
}

path_rel() {
  local root p n dir rest
  root=$(cd -P "$1" 2>/dev/null && pwd -P) || return 1
  case "$2" in /*) p=$2 ;; *) p="$1/$2" ;; esac
  n=$(path_norm "$p") || return 1
  # the longest existing directory of the path, physically — a symlink out of the worktree is outside it
  dir=$n; rest=""
  while [ "$dir" != / ] && [ -n "$dir" ] && [ ! -d "$dir" ]; do rest="/${dir##*/}$rest"; dir=${dir%/*}; done
  [ -n "$dir" ] || dir=/
  dir=$(cd -P "$dir" 2>/dev/null && pwd -P) || return 1
  n=$(path_norm "$dir$rest") || return 1
  case "$n" in "$root"/?*) printf '%s\n' "${n#"$root"/}"; return 0 ;; esac
  return 1
}

PATHS_AWK='
function g2re(g,    i, n, c, r) {
  r = ""; n = length(g); i = 1
  while (i <= n) {
    c = substr(g, i, 1)
    if (c == "*" && substr(g, i + 1, 1) == "*") {
      if (substr(g, i + 2, 1) == "/") { r = r "(.*/)?"; i += 3 } else { r = r ".*"; i += 2 }
      continue
    }
    if (c == "*") r = r "[^/]*"
    else if (c == "?") r = r "[^/]"
    else if (index(".$+(){}|", c)) r = r "[" c "]"
    else if (index("\\^[]", c)) r = r "\\" c
    else r = r c
    i++
  }
  return "^" r "$"
}
BEGIN {
  p = ENVIRON["PM_PATH"]; base = p; sub(/.*\//, "", base)
  n = split(ENVIRON["PM_GLOBS"], g, ",")
  for (i = 1; i <= n; i++) {
    x = g[i]; gsub(/^[ \t]+|[ \t]+$/, "", x)
    if (x == "") continue
    t = (index(x, "/") ? p : base)
    if (t ~ g2re(x)) { print x; exit }
  }
}'

path_matches() {
  PATH_GLOB=$(PM_PATH="$1" PM_GLOBS="$2" awk "$PATHS_AWK" </dev/null)
  [ -n "$PATH_GLOB" ]
}

profile_allows() {
  # sd: the SDD directory (SD of the caller — autopilot.sh, autopilot-guard.sh — else ai)
  local step=$1 c=$2 p=$3 sd=${SD:-ai} own mine
  own="$sd/changes/$2/"
  PROFILE_RULE=""
  case "$p" in
    ''|/*|..|../*|*/../*|*/..) PROFILE_RULE="a path outside the worktree is never writable"; return 1 ;;
    .autopilot|.autopilot/*) PROFILE_RULE=".autopilot/ is read-only for the model (the runner's files)"; return 1 ;;
  esac
  if path_matches "$p" "${CFG_PROTECTED_PATHS:-}"; then
    PROFILE_RULE="protected_paths: $PATH_GLOB"; return 1
  fi
  mine=0   # the path lies in this change's directory (no change named: no directory is its own)
  if [ -n "$c" ]; then case "$p" in "$own"?*) mine=1 ;; esac; fi
  case "$step" in
    '') return 0 ;;
    propose)
      [ "$mine" = 1 ] && return 0
      PROFILE_RULE="propose writes $own only"; return 1 ;;
    rework)
      [ "$mine" = 1 ] && return 0
      PROFILE_RULE="rework writes $own only (the Fixes tasks in tasks.md; the code comes in apply)"; return 1 ;;
    apply|sync|dependency-update)
      [ "$mine" = 1 ] && return 0
      case "$p" in
        "$sd"/changes/*) PROFILE_RULE="apply does not write another change's directory"; return 1 ;;
        "$sd"/specs|"$sd"/specs/*) PROFILE_RULE="apply does not write $sd/specs/ (the archive merges the deltas)"; return 1 ;;
      esac
      return 0 ;;
    verify)
      case "$p" in "${own}verification.md"|"${own}tasks.md") return 0 ;; esac
      PROFILE_RULE="verify writes ${own}verification.md and tasks.md only (fixes go through apply)"; return 1 ;;
    archive)
      case "$p" in "$sd"/specs/?*|"$sd"/changes/?*) return 0 ;; esac
      PROFILE_RULE="archive writes $sd/specs/ and $sd/changes/ only (the merged specs, the History row, the moved change)"; return 1 ;;
    triage) PROFILE_RULE="triage is read-only (Read, Grep, Glob)"; return 1 ;;
    *) PROFILE_RULE="unknown step '$step'"; return 1 ;;
  esac
}

protected_pathspecs() {
  printf '%s\n' "${CFG_PROTECTED_PATHS:-}" | tr ',' '\n' | awk '
    { g = $0; gsub(/^[ \t]+|[ \t]+$/, "", g); if (g == "") next
      print ":(glob)" (index(g, "/") ? "" : "**/") g }'
}
