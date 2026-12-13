#!/usr/bin/env bash
# rules.sh — the park rules: deterministic checks that send a change to a person, whatever the model decided
# (docs/autopilot.md#park-rules). None costs tokens.
#
# Sourced by scripts/autopilot.sh after paths.sh and step.sh (not run on its own); step.sh calls the rules at the
# moments of the table in docs/autopilot.md#park-rules. Every rule reads the worktree WT (step.sh worktree_path) and
# prints the text for the tracker comment; return 0 = nothing to report, 1 = park (or, for scope = warn, warn).
#
# Functions:
#   rule_active <rule>          0 when the config parks on <rule> (dependencies, db_tasks, scope, security)
#   rule_dependencies <change>  a file matching dependency_manifests changed against the merge base with the base
#                               branch: package.json — its dependencies, devDependencies, peerDependencies and
#                               optionalDependencies objects (jq; scripts and other fields do not count); any other
#                               manifest — any change. Lock files are not manifests. Silent on a dependency-update
#                               branch (<branch_prefix>chore-deps-*)
#   rule_db_tasks <change>      the open `[DB]` tasks of tasks.md, through `sdd-check.sh tasks` (the one task parser)
#   rule_scope <change>         the files `sdd-check.sh diff <change>` reports outside design.md's Affected Files that
#                               the branch itself changed against the merge base with the base branch (not what a merge
#                               of the base brought in — sync_base)
#   rule_security <change>      verification.md: the last `Security Review` stage row (a re-verify's row overrides an
#                               earlier one, as in `sdd-check.sh drift`) exists and is not N/A / skipped / empty
# Constants: SECURITY_STAGE_HEADING and SECURITY_STAGE_ROW — the stage of skills/verify/SKILL.md the security rule
#   reads; scripts/framework-lint.sh fails when the skill no longer has them.
# Environment: CFG_DEPENDENCY_MANIFESTS, CFG_BRANCH_PREFIX, CFG_BASE_BRANCH (config.sh); WT, BRANCH (step.sh).

SECURITY_STAGE_HEADING='## Stage 6: Security Review'
SECURITY_STAGE_ROW='Security Review'
DEPENDENCY_KEYS='dependencies devDependencies peerDependencies optionalDependencies'

# rule_active <dependencies|db_tasks|scope|security>: 0 when the config parks on that rule (dependencies = park,
# db_tasks = park, scope = park, security_stage = required); allow / warn / conditional → 1, the rule stays silent
rule_active() {
  case "$1" in
    dependencies) [ "$CFG_DEPENDENCIES" = park ] ;;
    db_tasks) [ "$CFG_DB_TASKS" = park ] ;;
    scope) [ "$CFG_SCOPE" = park ] ;;
    security) [ "$CFG_SECURITY_STAGE" = required ] ;;
    *) return 1 ;;
  esac
}

# _rules_base: the merge base of HEAD with origin/<base_branch> (empty: the remote HEAD)
_rules_base() {
  local b=$CFG_BASE_BRANCH
  [ -n "$b" ] || b=$(git -C "$WT" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
  [ -n "$b" ] || b=$(cd "$WT" && _remote_head)
  [ -n "$b" ] || return 1
  git -C "$WT" merge-base HEAD "origin/$b" 2>/dev/null
}

# _pkg_deps <rev> <path>: "<section> <TAB> <name> <TAB> <version>" of a package.json at <rev> (a missing file: none);
# 1 when the file is not valid JSON
_pkg_deps() {
  local s
  s=$(git -C "$WT" show "$1:$2" 2>/dev/null) || return 0
  printf '%s' "$s" | jq -r --arg keys "$DEPENDENCY_KEYS" '
    . as $p | ($keys | split(" "))[] as $k | ($p[$k] // {}) | to_entries[]
    | "\($k)\t\(.key)\t\(.value | if type == "string" then . else tojson end)"' 2>/dev/null
}

rule_dependencies() {
  local base files f old new lines out=""
  case "$BRANCH" in "${CFG_BRANCH_PREFIX}chore-deps-"*) return 0 ;; esac
  base=$(_rules_base)
  if [ -z "$base" ]; then
    echo "dependency rule: no merge base with the base branch — the manifests could not be compared"
    return 1
  fi
  files=$(git -C "$WT" -c core.quotepath=off diff --name-only --no-renames "$base" HEAD -- 2>/dev/null)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    path_matches "$f" "$CFG_DEPENDENCY_MANIFESTS" || continue
    lines=""
    if [ "${f##*/}" = package.json ] && old=$(_pkg_deps "$base" "$f") && new=$(_pkg_deps HEAD "$f"); then
      # added, changed and removed entries of the dependency objects only
      lines=$({ printf '%s\n' "$old" | awk 'NF { print "O\t" $0 }'; printf '%s\n' "$new" | awk 'NF { print "N\t" $0 }'; } | awk -F '\t' '
        $1 == "O" { o[$2 FS $3] = $4; next }
        { k = $2 FS $3; if (!(k in o)) printf "  + %s %s %s\n", $2, $3, $4
          else if (o[k] != $4) printf "  ~ %s %s %s → %s\n", $2, $3, o[k], $4
          seen[k] = 1 }
        END { for (k in o) if (!(k in seen)) { split(k, a, FS); printf "  - %s %s %s\n", a[1], a[2], o[k] } }' | sort)
      [ -n "$lines" ] || continue
    else
      lines=$(git -C "$WT" diff -U0 "$base" HEAD -- "$f" 2>/dev/null | awk '
        /^(\+\+\+|---) / { next } /^[+-]/ { if (++n <= 20) print "  " $0 } END { if (n > 20) printf "  … %d more lines\n", n - 20 }')
      [ -n "$lines" ] || lines="  (the file changed)"
    fi
    out="$out- dependency change: \`$f\`:
$lines
"
  done <<EOF
$files
EOF
  [ -n "$out" ] || return 0
  printf '%s' "$out"
  return 1
}

rule_db_tasks() {
  local out
  out=$(cd "$WT" && bash "$SDD_CHECK" tasks "$1" 2>/dev/null | awk -F '\t' '
    $1 != "DONE" && $4 ~ /\[DB\]/ { t = $4; sub(/^[ \t]*- \[.\][ \t]*/, "", t); print "- " t }')
  [ -n "$out" ] || return 0
  printf '%s\n' "$out"
  return 1
}

rule_scope() {
  local out base own
  out=$(cd "$WT" && bash "$SDD_CHECK" diff "$1" 2>/dev/null | sed -n 's/^INFO  \(.*\) outside Affected Files.*$/- `\1`/p')
  [ -n "$out" ] || return 0
  # a merge of the base branch (sync_base) brings the base's files into that diff: only the branch's own changes
  # against the merge base with origin/<base> count
  if base=$(_rules_base) && [ -n "$base" ]; then
    own=$({ git -C "$WT" -c core.quotepath=off diff --name-only "$base" -- 2>/dev/null
            git -C "$WT" -c core.quotepath=off ls-files --others --exclude-standard 2>/dev/null; } | sed 's/^/- `/; s/$/`/')
    out=$(printf '%s\n' "$out" | grep -Fxf <(printf '%s\n' "$own") 2>/dev/null)
    [ -n "$out" ] || return 0
  fi
  printf '%s\n' "$out"
  return 1
}

rule_security() {
  local f="$WT/$SD/changes/$1/verification.md" st
  if [ ! -f "$f" ]; then echo "- no $SD/changes/$1/verification.md"; return 1; fi
  st=$(ROW="$SECURITY_STAGE_ROW" awk -F '|' '
    function trim(s) { gsub(/[*`]/, "", s); sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    /^[ \t]*\|/ && NF >= 4 && trim($3) == ENVIRON["ROW"] { s = trim($4); found = 1 }
    END { if (found) print (s == "" ? "(empty)" : s) }' "$f")
  if [ -z "$st" ]; then
    echo "- verification.md has no \`$SECURITY_STAGE_ROW\` stage row (\`/regent:verify\` › \`$SECURITY_STAGE_HEADING\`)"
    return 1
  fi
  case "$st" in
    *N/A*|*n/a*|*[Ss]kip*|*[Nn]ot\ run*|-|—|'(empty)')
      echo "- the \`$SECURITY_STAGE_ROW\` stage is \`$st\` in verification.md — not run"
      return 1 ;;
  esac
  return 0
}
