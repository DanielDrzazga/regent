#!/usr/bin/env bash
# Tests for section 9 (Release) of scripts/framework-lint.sh: a version that is already tagged on another commit is an
# ERROR on main and in CI, a WARN on a feature branch with entries under [Unreleased]. The section is cut out of the lint and run
# alone in a small repository.
#
# Usage: bash scripts/tests/framework-lint-release.test.sh

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/lint-release-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
{ echo 'err() { echo "ERROR $1"; }; warn() { echo "WARN  $1"; }'
  awk '/^# --- 9\. Release/ { f = 1 } f; f && /^fi$/ { exit }' "$HERE/../framework-lint.sh"; } > "$T/section.sh"
grep -q 'is already released' "$T/section.sh" || { echo "FAIL section 9 not found in framework-lint.sh"; exit 1; }

R="$T/repo"; mkdir -p "$R/.claude-plugin"; cd "$R" || exit 1
git init -q .; git symbolic-ref HEAD refs/heads/main
git config user.name t; git config user.email t@example.com; git config commit.gpgsign false; git config tag.gpgsign false
printf '{\n  "version": "1.2.0"\n}\n' > .claude-plugin/plugin.json
printf '# Changelog\n\n## [1.2.0] - 2026-01-01\n\n- a\n' > CHANGELOG.md
git add .claude-plugin/plugin.json CHANGELOG.md; git commit -qm one; git tag v1.2.0

# expect <name> <CI value> <ERROR|WARN|none>
expect() {
  local out got=none
  out=$(CI=$2 bash "$T/section.sh" 2>&1)
  case "$out" in *"ERROR v1.2.0 is already released"*) got=ERROR ;; *"WARN  v1.2.0 is already released"*) got=WARN ;; esac
  if [ "$got" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL [$1] $got, expected $3: $out"; fi
}

expect "main at the tag" "" none
printf '# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n- b\n\n## [1.2.0] - 2026-01-01\n\n- a\n' > CHANGELOG.md
git add CHANGELOG.md; git commit -qm two
expect "main, unreleased entries" "" ERROR
expect "main in CI" true ERROR
git checkout -q -b feat/x
expect "a feature branch, unreleased entries" "" WARN
expect "a feature branch in CI" true ERROR
git checkout -q --detach
expect "a detached HEAD, unreleased entries" "" WARN
expect "a detached HEAD in CI" true ERROR
git checkout -q feat/x
printf '# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n## [1.2.0] - 2026-01-01\n\n- a\n' > CHANGELOG.md
expect "a feature branch, only an empty heading under Unreleased" "" ERROR
printf '{\n  "version": "1.2.1"\n}\n' > .claude-plugin/plugin.json
printf '# Changelog\n\n## [1.2.1] - 2026-01-02\n\n- b\n' > CHANGELOG.md
expect "the version bumped" "" none

echo "framework-lint-release.test.sh: $pass passed, $fail failed"
[ "$fail" = 0 ]
