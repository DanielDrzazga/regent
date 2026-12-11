#!/usr/bin/env bash
# Tests for bin/regent-sdd-check — the plugin's PATH command: runs scripts/sdd-check.sh from any directory,
# also through a symlink, without CLAUDE_PLUGIN_ROOT; passes the arguments and the exit code through.
# Usage: bash scripts/tests/bin.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
HERE=$(cd "$(dirname "$0")" && pwd)
BIN="$HERE/../../bin/regent-sdd-check"
T=$(mktemp -d "${TMPDIR:-/tmp}/bin-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/p/ai/changes" "$T/links/nested"
pass=0
fail=0

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
# The wrapper runs with THE SAME interpreter as the tests ($BASH) — `/bin/bash test.sh` tests bash 3.2.
run() { out=$(cd "$T/p" && env -u CLAUDE_PLUGIN_ROOT PATH="$T/links:$PATH" "$BASH" "$@" 2>&1); code=$?; }

name="executable"
out=""
if [ -x "$BIN" ]; then ok; else ko "bin/regent-sdd-check is not executable"; fi

name="from another directory: status runs, exit 0"
run "$BIN" status
if [ "$code" -eq 0 ]; then ok; else ko "exit code $code"; fi
if printf '%s\n' "$out" | grep -q '^RESULT: '; then ok; else ko "no RESULT line"; fi

name="through a relative symlink chain on PATH"
ln -s "$BIN" "$T/links/nested/abs"
ln -s nested/abs "$T/links/regent-sdd-check"
out=$(cd "$T/p" && env -u CLAUDE_PLUGIN_ROOT PATH="$T/links:$PATH" regent-sdd-check status 2>&1); code=$?
if [ "$code" -eq 0 ]; then ok; else ko "exit code $code"; fi
if printf '%s\n' "$out" | grep -q '^RESULT: '; then ok; else ko "no RESULT line"; fi

name="arguments and exit code passed through"
run "$BIN" no-such-mode
if [ "$code" -eq 2 ]; then ok; else ko "exit code $code, expected 2 (invalid usage)"; fi
run "$T/links/regent-sdd-check" change missing-change
if [ "$code" -ne 0 ] && printf '%s\n' "$out" | grep -q 'missing-change'; then ok; else ko "exit code $code, argument not passed"; fi

echo "bin tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
