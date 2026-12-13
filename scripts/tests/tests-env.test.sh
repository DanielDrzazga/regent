#!/usr/bin/env bash
# Tests of the test suite itself: no test inherits the caller's Regent environment.
# (1) every other scripts/tests/*.test.sh unsets REGENT_* and EVAL_REGENT_* right after `set -u` (the line below);
# (2) autopilot-split.test.sh and session-context.test.sh pass under a poisoned environment (budgets, a tracker token,
#     the autopilot switches, the autopilot paths pointing into a poison directory) and leave that directory empty;
# (3) check 1 fails, naming the file, on a temp copy of a test file without the line.
# Usage: bash scripts/tests/tests-env.test.sh [--lines-only]   (exit code 0 = all green)
#   --lines-only   check 1 only, on the *.test.sh next to this file (used by check 3 on its temp copy)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
SELF=$(basename "$0")
LINE="unset \$(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test"
pass=0
fail=0
name=""
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; }

# check 1: every other test file carries the line
name="every test file starts with the unset line"
for f in "$HERE"/*.test.sh; do
  [ "$(basename "$f")" = "$SELF" ] && continue
  grep -qxF -- "$LINE" "$f" && ok || bad "$(basename "$f") lacks the line: $LINE"
done

if [ "${1:-}" = --lines-only ]; then
  echo "tests-env.test.sh: $pass passed, $fail failed"
  [ "$fail" -eq 0 ]; exit
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/tests-env-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)

# check 2: two tests under the poisoned environment
POISON="$T/poison"
mkdir -p "$POISON"
for t in autopilot-split.test.sh session-context.test.sh; do
  name="$t passes under a poisoned Regent environment"
  out=$(env REGENT_BUDGET_FIVE_HOUR_USD=0.01 REGENT_BUDGET_WEEKLY_USD=0.01 REGENT_TRACKER_TOKEN=poison \
    REGENT_AUTOPILOT=1 EVAL_REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_HOME="$POISON/home" \
    REGENT_LIMITS_FILE="$POISON/limits" REGENT_AUTOPILOT_ENV="$POISON/env" REGENT_AUTOPILOT_PROJECTS="$POISON/projects" \
    "$BASH" "$HERE/$t" 2>&1); code=$?
  [ "$code" -eq 0 ] && ok || { bad "exit $code"; printf '%s\n' "$out" | tail -5 | sed 's/^/      /'; }
done
name="the poison directory stays empty"
[ -z "$(ls -A "$POISON")" ] && ok || bad "written: $(ls -A "$POISON" | tr '\n' ' ')"

# check 3: a test file without the line is named (on a temp copy, never on the repo)
name="a test file without the line fails check 1 and is named"
mkdir -p "$T/copy"
cp "$HERE/$SELF" "$HERE/usage.test.sh" "$T/copy/"
out=$("$BASH" "$T/copy/$SELF" --lines-only 2>&1); code=$?
[ "$code" -eq 0 ] && ok || bad "control (line present): exit $code — $out"
grep -vxF -- "$LINE" "$HERE/usage.test.sh" > "$T/copy/usage.test.sh"
out=$("$BASH" "$T/copy/$SELF" --lines-only 2>&1); code=$?
[ "$code" -ne 0 ] && ok || bad "exit 0 without the line"
case "$out" in *"usage.test.sh lacks the line"*) ok ;; *) bad "the file is not named: $out" ;; esac

echo "tests-env.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
