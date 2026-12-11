#!/usr/bin/env bash
# Tests for scripts/autopilot/paths.sh — glob matching (**, *, ?, dotfiles, a trailing *, a glob without /),
# path normalization (./, //, .., a path escaping the worktree, a symlinked root), and the step profiles.
# Usage: bash scripts/tests/autopilot-paths.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/../autopilot/paths.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-paths-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0
fail=0

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

DEFAULT='.gitlab-ci.yml,.github/**,Dockerfile*,docker-compose*.yml,.env*,.claude/**,ai/autopilot.conf,ai/docs/**,**/migrations/**'

# m <0|1> <path> <globs>: path_matches returns 0 (match) or 1
m() {
  path_matches "$2" "$3"; local r=$?
  [ "$r" -eq "$1" ] && ok || bad "path_matches '$2' '$3' → $r, expected $1"
}
m 0 .gitlab-ci.yml "$DEFAULT"
m 0 .github/workflows/ci.yml "$DEFAULT"
m 0 Dockerfile "$DEFAULT"
m 0 Dockerfile.prod "$DEFAULT"
m 0 services/api/Dockerfile "$DEFAULT"          # a glob without / matches the file name at any depth
m 0 docker-compose.override.yml "$DEFAULT"
m 1 docker-compose.yaml "$DEFAULT"
m 0 .env "$DEFAULT"
m 0 .env.local "$DEFAULT"
m 0 apps/web/.env.production "$DEFAULT"
m 0 .claude/settings.json "$DEFAULT"
m 0 ai/autopilot.conf "$DEFAULT"
m 1 src/ai/autopilot.conf "$DEFAULT"            # a glob with / matches from the root
m 0 ai/docs/architecture.md "$DEFAULT"
m 0 ai/docs/patterns/logging.md "$DEFAULT"      # ** any depth
m 0 migrations/001.sql "$DEFAULT"               # **/ also no segment
m 0 db/migrations/001.sql "$DEFAULT"
m 0 a/b/c/migrations/x/y.sql "$DEFAULT"
m 1 src/migrations.ts "$DEFAULT"
m 1 src/app.ts "$DEFAULT"
m 1 README.md "$DEFAULT"
m 1 ai/changes/c/proposal.md "$DEFAULT"
m 0 src/a.ts 'src/*.ts'
m 1 src/sub/a.ts 'src/*.ts'                      # * stays within one segment
m 0 src/sub/a.ts 'src/**/*.ts'
m 0 src/a.ts 'src/**/*.ts'
m 0 src/.hidden 'src/*'                          # * matches a dotfile
m 0 notes.txt 'notes.???'
m 1 notes.text 'notes.???'
m 0 a.b 'a.b'
m 1 axb 'a.b'                                    # . is literal
m 0 'x(1)+y' 'x(1)+y'
m 1 anything ''
m 1 src/a.ts ' , ,'
m 0 src/a.ts 'docs/**, src/a.ts '                 # spaces around items
path_matches Dockerfile.dev "$DEFAULT"; [ "$PATH_GLOB" = 'Dockerfile*' ] && ok || bad "PATH_GLOB '$PATH_GLOB'"

# n <expected|FAIL> <path>
n() {
  local out r
  out=$(path_norm "$2"); r=$?
  if [ "$1" = FAIL ]; then [ "$r" -ne 0 ] && ok || bad "path_norm '$2' → '$out', expected a failure"
  else [ "$r" -eq 0 ] && [ "$out" = "$1" ] && ok || bad "path_norm '$2' → '$out' ($r), expected '$1'"; fi
}
n src/a.ts ./src/a.ts
n src/a.ts src//a.ts
n src/a.ts src/./x/../a.ts
n /w/src/a.ts /w/x/../src/a.ts
n / /..
n FAIL ../a.ts
n FAIL src/../../a.ts

# r <expected|FAIL> <root> <path>
r() {
  local out rc
  out=$(path_rel "$2" "$3"); rc=$?
  if [ "$1" = FAIL ]; then [ "$rc" -ne 0 ] && ok || bad "path_rel '$2' '$3' → '$out', expected a failure"
  else [ "$rc" -eq 0 ] && [ "$out" = "$1" ] && ok || bad "path_rel '$2' '$3' → '$out' ($rc), expected '$1'"; fi
}
mkdir -p "$T/wt/src" "$T/other"
ln -s "$T/wt" "$T/link"
ln -s "$T/other" "$T/wt/out"
r src/a.ts "$T/wt" "$T/wt/src/a.ts"
r src/new/dir/a.ts "$T/wt" "$T/wt/src/new/dir/a.ts"
r src/a.ts "$T/wt" src/a.ts
r src/a.ts "$T/wt" ./src/../src/a.ts
r src/a.ts "$T/link" "$T/wt/src/a.ts"            # the root through a symlink, the path physical
r src/a.ts "$T/wt" "$T/link/src/a.ts"            # the other way round
r FAIL "$T/wt" "$T/other/a.ts"
r FAIL "$T/wt" "$T/wt/../other/a.ts"
r FAIL "$T/wt" ../other/a.ts
r FAIL "$T/wt" "$T/wt/out/a.ts"                  # a symlink in the worktree pointing out of it
r FAIL "$T/wt" "$T/wt"
r FAIL "$T/wt" /etc/passwd

# p <0|1> <step> <change> <path>
CFG_PROTECTED_PATHS=$DEFAULT
p() {
  profile_allows "$2" "$3" "$4"; local rc=$?
  [ "$rc" -eq "$1" ] && ok || bad "profile_allows '$2' '$3' '$4' → $rc ($PROFILE_RULE), expected $1"
}
p 0 propose c-1 ai/changes/c-1/proposal.md
p 0 propose c-1 ai/changes/c-1/specs/demo.md
p 1 propose c-1 src/a.ts
p 1 propose c-1 ai/changes/c-2/proposal.md
p 1 propose c-1 ai/changes/c-10/proposal.md
p 1 propose c-1 ai/specs/demo.md
p 1 propose c-1 ai/changes/c-1
p 0 apply c-1 src/a.ts
p 0 apply c-1 package.json
p 0 apply c-1 ai/changes/c-1/tasks.md
p 1 apply c-1 ai/changes/c-2/tasks.md
p 1 apply c-1 ai/specs/demo.md
p 1 apply c-1 .gitlab-ci.yml
p 1 apply c-1 db/migrations/002.sql
p 1 apply c-1 ai/docs/architecture.md
p 1 apply c-1 .autopilot/issue.md
p 1 apply c-1 ../outside.ts
p 1 apply c-1 src/../../outside.ts
p 1 apply c-1 /etc/passwd
p 0 verify c-1 ai/changes/c-1/verification.md
p 0 verify c-1 ai/changes/c-1/tasks.md
p 1 verify c-1 ai/changes/c-1/proposal.md
p 1 verify c-1 src/a.ts
p 0 rework c-1 ai/changes/c-1/tasks.md            # a rework round's planning: the Fixes tasks, no code
p 0 rework c-1 ai/changes/c-1/proposal.md
p 1 rework c-1 src/a.ts
p 1 rework c-1 ai/changes/c-2/tasks.md
p 1 rework c-1 .autopilot/replies.md
p 0 sync c-1 src/a.ts                             # the session that resolves a merge conflict: the apply profile
p 0 sync c-1 ai/changes/c-1/tasks.md
p 1 sync c-1 ai/specs/demo.md
p 1 sync c-1 ai/changes/c-2/tasks.md
p 1 sync c-1 .github/workflows/ci.yml
p 0 dependency-update "" package.json                 # the idle chore: the apply profile, no change of its own
p 0 dependency-update "" src/a.ts
p 1 dependency-update "" ai/changes/c-1/tasks.md
p 1 dependency-update "" .github/workflows/ci.yml
p 0 archive c-1 ai/specs/demo.md                  # /regent:archive after the merge: the merged specs, the moved change
p 0 archive c-1 ai/changes/archive/2026-11-16-c-1/proposal.md
p 0 archive c-1 ai/changes/c-1/usage.md
p 1 archive c-1 src/a.ts
p 1 archive c-1 ai/docs/architecture.md
p 1 archive c-1 .autopilot/retro
p 1 triage "" src/a.ts                       # triage is read-only
p 1 triage "" ai/changes/c-1/tasks.md
p 1 bogus c-1 src/a.ts
p 0 '' '' src/a.ts                               # no step named: only the every-step rules
p 1 '' '' .autopilot/answers.md
p 1 '' '' .env
p 1 propose '' ai/changes/x/proposal.md         # no change named: no directory is its own
p 1 apply '' ai/changes/x/proposal.md
profile_allows apply c-1 .github/workflows/x.yml
case "$PROFILE_RULE" in *'protected_paths: .github/**'*) ok ;; *) bad "rule text '$PROFILE_RULE'" ;; esac
profile_allows propose c-1 src/a.ts
case "$PROFILE_RULE" in *'propose writes ai/changes/c-1/ only'*) ok ;; *) bad "rule text '$PROFILE_RULE'" ;; esac
CFG_PROTECTED_PATHS='src/secret/**'
p 0 apply c-1 .gitlab-ci.yml                     # the list is the config's, not a fixed one
p 1 apply c-1 src/secret/key.ts
# a configured SDD directory (SD, resolved by autopilot.sh from .claude/regent.conf): the profiles follow it
SD=docs/sdd
p 0 propose c-1 docs/sdd/changes/c-1/proposal.md
p 1 propose c-1 ai/changes/c-1/proposal.md
p 1 apply c-1 docs/sdd/changes/c-2/tasks.md
p 1 apply c-1 docs/sdd/specs/demo.md
p 0 apply c-1 ai/specs/demo.md
p 0 verify c-1 docs/sdd/changes/c-1/verification.md
p 0 archive c-1 docs/sdd/changes/archive/2026-11-16-c-1/proposal.md
p 1 archive c-1 ai/specs/demo.md
profile_allows propose c-1 src/a.ts
case "$PROFILE_RULE" in *'propose writes docs/sdd/changes/c-1/ only'*) ok ;; *) bad "rule text '$PROFILE_RULE'" ;; esac
unset SD

echo "autopilot-paths.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
