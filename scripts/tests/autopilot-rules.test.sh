#!/usr/bin/env bash
# Tests for scripts/autopilot/rules.sh — the park rules, called through a sourced scripts/autopilot.sh in a fixture
# project with a local bare repo as origin. No network, no claude.
# Usage: bash scripts/tests/autopilot-rules.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-rules-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-rules.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

mkdir -p "$T/home"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config" REGENT_AUTOPILOT_HOME="$T/aphome"

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_empty() { [ -z "$out" ] && ok || bad "output not empty"; }

# origin with master: a package.json with dependencies and a script, requirements.txt, a source file
git init -q --bare "$T/origin.git"
P="$T/proj"
git clone -q "$T/origin.git" "$P" 2>/dev/null
mkdir -p "$P/ai/docs" "$P/src"
echo "# Architecture" > "$P/ai/docs/architecture.md"
printf '{\n  "name": "app",\n  "scripts": { "test": "node t.js" },\n  "dependencies": { "left-pad": "1.0.0" },\n  "devDependencies": { "jest": "29.0.0" }\n}\n' > "$P/package.json"
printf 'requests==2.31.0\n' > "$P/requirements.txt"
echo 'export const a = 1;' > "$P/src/a.ts"
printf 'enabled = true\n' > "$P/ai/autopilot.conf"
git -C "$P" add -f ai/docs/architecture.md package.json requirements.txt src/a.ts ai/autopilot.conf
git -C "$P" commit -q -m init
git -C "$P" push -q origin master 2>/dev/null
git -C "$P" fetch -q origin
C=t-1-demo
D="$P/ai/changes/$C"

# fresh [branch]: the change branch from origin/master again, with a committed change (Affected Files: src/a.ts)
fresh() {
  git -C "$P" checkout -q -f master
  git -C "$P" branch -q -D "${1:-regent/$C}" 2>/dev/null
  git -C "$P" checkout -q -b "${1:-regent/$C}" origin/master
  mkdir -p "$D/specs"
  printf '# Proposal: %s\n\n| Field | Value |\n|-------|-------|\n| Status | Approved |\n' "$C" > "$D/proposal.md"
  printf '# Design\n\n### Affected Files\n\n| Layer | Changes | Files |\n|-------|---------|-------|\n| Domain | demo | `src/a.ts` |\n' > "$D/design.md"
  printf '# Tasks: %s\n\n## Implementation\n- [ ] T-01: [BE] step one — REQ-001/AC-1 — verification: test\n' "$C" > "$D/tasks.md"
  git -C "$P" add -f "ai/changes/$C/proposal.md" "ai/changes/$C/design.md" "ai/changes/$C/tasks.md"
  git -C "$P" commit -q -m "docs: change $C"
}
# commit <message> <file>…: commit the listed files on the current branch
commit() { local m=$1; shift; git -C "$P" add -f "$@"; git -C "$P" commit -q -m "$m"; }
# rule <function> [conf line…]: a function of the sourced autopilot.sh with WT = the project, BRANCH = its branch
rule() {
  local fn=$1; shift
  { printf 'enabled = true\n'; [ $# -eq 0 ] || printf '%s\n' "$@"; } > "$P/ai/autopilot.conf"
  out=$(cd "$P" && "$BASH" -c '. "$1"; config_load >/dev/null || exit 9
    WT=$(pwd); BRANCH=$(git rev-parse --abbrev-ref HEAD); "$2" "$3"' _ "$AP" "$fn" "$C" 2>&1)
  code=$?
}
pkg() { printf '{\n  "name": "app",\n  "scripts": { "test": "%s" },\n  "dependencies": { %s },\n  "devDependencies": { "jest": "29.0.0" }\n}\n' "$1" "$2" > "$P/package.json"; }

# ---------------------------------------------------------------- dependencies
name="dependencies: nothing changed → silent"; fresh
rule rule_dependencies; expect_code 0; expect_empty

name="dependencies: a new dependency in package.json → park, the entry named"; fresh
pkg "node t.js" '"left-pad": "1.0.0", "evil-pkg": "^6.6.6"'; commit "feat: add" package.json
rule rule_dependencies; expect_code 1
expect_has '- dependency change: `package.json`:'; expect_has '+ dependencies evil-pkg ^6.6.6'; expect_not 'left-pad'

name="dependencies: a bumped version → park, old → new"; fresh
pkg "node t.js" '"left-pad": "1.3.0"'; commit "chore: bump" package.json
rule rule_dependencies; expect_code 1; expect_has '~ dependencies left-pad 1.0.0 → 1.3.0'

name="dependencies: a removed devDependency → park"; fresh
printf '{ "name": "app", "scripts": { "test": "node t.js" }, "dependencies": { "left-pad": "1.0.0" } }\n' > "$P/package.json"
commit "chore: drop jest" package.json
rule rule_dependencies; expect_code 1; expect_has '- devDependencies jest 29.0.0'

name="dependencies: only a script changed → silent"; fresh
pkg "jest --ci" '"left-pad": "1.0.0"'; commit "chore: script" package.json
rule rule_dependencies; expect_code 0; expect_empty

name="dependencies: a lock file only → silent"; fresh
echo '{"lockfileVersion": 3}' > "$P/package-lock.json"; commit "chore: lock" package-lock.json
rule rule_dependencies; expect_code 0; expect_empty

name="dependencies: requirements.txt changed → park with the changed lines"; fresh
printf 'requests==2.32.0\n' > "$P/requirements.txt"; commit "chore: req" requirements.txt
rule rule_dependencies; expect_code 1
expect_has '- dependency change: `requirements.txt`:'; expect_has '-requests==2.31.0'; expect_has '+requests==2.32.0'

name="dependencies: a nested manifest (glob without /) and a new package.json → park"; fresh
mkdir -p "$P/apps/api"; printf '{ "dependencies": { "express": "4.0.0" } }\n' > "$P/apps/api/package.json"
commit "feat: api" apps/api/package.json
rule rule_dependencies; expect_code 1; expect_has '`apps/api/package.json`'; expect_has '+ dependencies express 4.0.0'

name="dependencies: invalid JSON in package.json → any change counts"; fresh
printf '{ "dependencies": { "left-pad": "1.0.0", }\n' > "$P/package.json"; commit "feat: broken" package.json
rule rule_dependencies; expect_code 1; expect_has '`package.json`'

name="dependencies: a dependency-update branch (<branch_prefix>chore-deps-*) → silent"; fresh regent/chore-deps-2026-11-17
pkg "node t.js" '"left-pad": "1.3.0"'; commit "chore: bump" package.json
rule rule_dependencies; expect_code 0; expect_empty

name="dependencies: dependency_manifests narrowed → a manifest left out is silent"; fresh
printf 'requests==2.32.0\n' > "$P/requirements.txt"; commit "chore: req" requirements.txt
rule rule_dependencies "dependency_manifests = package.json"; expect_code 0; expect_empty

# ---------------------------------------------------------------- [DB] tasks
name="db_tasks: no [DB] task → silent"; fresh
rule rule_db_tasks; expect_code 0; expect_empty

name="db_tasks: an open [DB] task → park, listed; a done one is not"; fresh
printf -- '- [ ] T-02: [DB] Migration: users table — REQ-001 — verification: up/down/up\n- [x] T-03: [DB] old index — REQ-001\n' >> "$D/tasks.md"
commit "docs: db" "ai/changes/$C/tasks.md"
rule rule_db_tasks; expect_code 1
expect_has '- T-02: [DB] Migration: users table'; expect_not 'T-03'; expect_not 'T-01'

name="db_tasks: a [DB] task inside a code block is no task"; fresh
printf -- '\n```\n- [ ] T-09: [DB] example\n```\n' >> "$D/tasks.md"; commit "docs: ex" "ai/changes/$C/tasks.md"
rule rule_db_tasks; expect_code 0; expect_empty

# ---------------------------------------------------------------- scope
name="scope: only Affected Files and tests changed → silent"; fresh
echo '// 2' >> "$P/src/a.ts"; mkdir -p "$P/test"; echo t > "$P/test/a.test.ts"; commit "feat: T-01" src/a.ts test/a.test.ts
rule rule_scope; expect_code 0; expect_empty

name="scope: a file outside Affected Files → park, the file named"; fresh
echo 'export const b = 2;' > "$P/src/b.ts"; commit "feat: b" src/b.ts
rule rule_scope; expect_code 1; expect_has '- `src/b.ts`'; expect_not 'src/a.ts'

# ---------------------------------------------------------------- security stage
# ver <security status | -> [re-verify status]: verification.md with the stage table (- = no security row)
ver() {
  { printf '# Verification: %s\n\nVerdict: PASS\nDate: 2026-11-17\nCommit HEAD: abc\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n' "$C"
    [ "$1" = - ] || printf '| 6 | Security Review | %s |\n' "$1"
    printf '| 9 | Git & Release | ✅ |\n'
    [ -z "${2:-}" ] || printf '\n## Re-verify 2 — 2026-11-17\n\nVerdict: PASS\n\n| # | Stage | Status |\n|---|-------|--------|\n| 6 | **Security Review** | %s |\n' "$2"
  } > "$D/verification.md"
}
name="security: the stage run (✅) → ok"; fresh; ver "✅"
rule rule_security; expect_code 0; expect_empty
name="security: run with warnings → ok"; ver "⚠️ 1 MEDIUM"
rule rule_security; expect_code 0
name="security: N/A → not run"; ver "N/A"
rule rule_security; expect_code 1; expect_has 'is `N/A` in verification.md — not run'
name="security: the template's '✅ / N/A' left in → not run"; ver "✅ / N/A"
rule rule_security; expect_code 1
name="security: skipped → not run"; ver "skipped (no trigger)"
rule rule_security; expect_code 1
name="security: the row missing → not run, the skill heading named"; ver -
rule rule_security; expect_code 1; expect_has 'no `Security Review` stage row'; expect_has '## Stage 6: Security Review'
name="security: a re-verify row overrides round 1 (N/A then ✅)"; ver "N/A" "✅"
rule rule_security; expect_code 0
name="security: no verification.md → not run"; rm -f "$D/verification.md"
rule rule_security; expect_code 1; expect_has 'no ai/changes/t-1-demo/verification.md'

# ---------------------------------------------------------------- the switches
name="rule_active: the defaults park on every rule"
for r in dependencies db_tasks scope security; do
  rule rule_active; out=$(cd "$P" && "$BASH" -c '. "$1"; config_load >/dev/null; rule_active "$2" && echo on' _ "$AP" "$r" 2>&1)
  [ "$out" = on ] && ok || bad "$r not active by default"
done
name="rule_active: allow / warn / conditional → silent"
for kv in "dependencies = allow:dependencies" "db_tasks = allow:db_tasks" "scope = warn:scope" "security_stage = conditional:security"; do
  printf 'enabled = true\n%s\n' "${kv%%:*}" > "$P/ai/autopilot.conf"
  out=$(cd "$P" && "$BASH" -c '. "$1"; config_load || exit 9; rule_active "$2" && echo on || echo off' _ "$AP" "${kv##*:}" 2>&1)
  [ "$out" = off ] && ok || bad "${kv%%:*} still active"
done

echo "autopilot-rules.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
