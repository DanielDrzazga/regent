#!/usr/bin/env bash
# Tests for scripts/session-tokens.sh — the transcript directory is found as scripts/usage.sh finds it.
# Usage: bash scripts/tests/session-tokens.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
ST="$(cd "$(dirname "$0")" && pwd)/../session-tokens.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/session-tokens.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
name=""
out=""
code=0

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }

command -v jq >/dev/null 2>&1 || { echo "session-tokens tests: 0 passed, 0 failed (SKIP: no jq — session-tokens requires it)"; exit 0; }

P="$T/my project"
mkdir -p "$P" "$T/home"
# Claude Code's directory name for a project: its path with every non-alphanumeric character a "-"
mangled=$(cd "$P" && pwd | sed 's/[^A-Za-z0-9]/-/g')
transcript() { # dir session
  mkdir -p "$1"
  {
    printf '{"type":"user","promptId":"p1","timestamp":"2026-11-10T10:00:00.000Z","message":{"role":"user","content":"hello"}}\n'
    printf '{"type":"assistant","message":{"id":"m1","usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":500}}}\n'
  } > "$1/$2.jsonl"
}

name="no argument: the project's latest session under CLAUDE_CONFIG_DIR"
transcript "$T/cfg/projects/$mangled" s-cfg
out=$(cd "$P" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" "$BASH" "$ST" 2>&1); code=$?
expect_code 0; expect_has 'SESSION: s-cfg'; expect_has 'new 1k'

name="a session ID is searched under CLAUDE_CONFIG_DIR"
out=$(cd "$P" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" "$BASH" "$ST" s-cfg 2>&1); code=$?
expect_code 0; expect_has 'SESSION: s-cfg'

name="no argument: REGENT_TRANSCRIPTS wins (as in usage.sh)"
transcript "$T/trx" s-env
out=$(cd "$P" && HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" REGENT_TRANSCRIPTS="$T/trx" "$BASH" "$ST" 2>&1); code=$?
expect_code 0; expect_has 'SESSION: s-env'

name="no argument, no CLAUDE_CONFIG_DIR: ~/.claude/projects"
transcript "$T/home/.claude/projects/$mangled" s-home
out=$(cd "$P" && env -u CLAUDE_CONFIG_DIR -u REGENT_TRANSCRIPTS HOME="$T/home" "$BASH" "$ST" 2>&1); code=$?
expect_code 0; expect_has 'SESSION: s-home'

name="no transcripts: exit 2"
rm -rf "$T/home/.claude"
out=$(cd "$P" && env -u CLAUDE_CONFIG_DIR -u REGENT_TRANSCRIPTS HOME="$T/home" "$BASH" "$ST" 2>&1); code=$?
expect_code 2; expect_has 'ERROR no transcripts in'

echo "session-tokens tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
