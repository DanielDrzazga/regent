#!/usr/bin/env bash
# Tests for scripts/hooks/autopilot-guard.sh — PreToolUse hook JSON on stdin, the expected exit code and message;
# per step an allowed and a blocked path, silent without REGENT_AUTOPILOT=1, protected paths, .autopilot/.
# Usage: bash scripts/tests/autopilot-guard.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HOOK="$(cd "$(dirname "$0")" && pwd)/../hooks/autopilot-guard.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-guard-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
pass=0
fail=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-guard.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

WT="$T/wt"
mkdir -p "$WT/src" "$WT/ai/changes/c-1" "$WT/.autopilot"
git -C "$WT" init -q 2>/dev/null

# expect <code> <step> <tool> <path> [stderr text]: the hook in the worktree with REGENT_AUTOPILOT=1
expect() {
  local json err code
  if [ "$3" = NotebookEdit ]; then
    json=$(jq -cn --arg t "$3" --arg p "$4" --arg c "$WT" '{hook_event_name: "PreToolUse", tool_name: $t, cwd: $c, tool_input: {notebook_path: $p}}')
  else
    json=$(jq -cn --arg t "$3" --arg p "$4" --arg c "$WT" '{hook_event_name: "PreToolUse", tool_name: $t, cwd: $c, tool_input: {file_path: $p, content: "x"}}')
  fi
  err=$(printf '%s' "$json" | (cd "$WT" && env -u CLAUDE_PROJECT_DIR REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_STEP="$2" \
    REGENT_AUTOPILOT_CHANGE=c-1 ${GUARD_ENV:-} "$BASH" "$HOOK") 2>&1 >/dev/null)
  code=$?
  if [ "$code" -ne "$1" ]; then fail=$((fail + 1)); echo "FAIL: $2 $3 '$4' → code $code, expected $1 ($err)"; return; fi
  if [ -n "${5:-}" ] && ! printf '%s' "$err" | grep -qF -- "$5"; then
    fail=$((fail + 1)); echo "FAIL: $2 $3 '$4' → stderr '$err', expected '$5'"; return
  fi
  pass=$((pass + 1))
}

# propose: its own change directory only
expect 0 propose Write "$WT/ai/changes/c-1/proposal.md"
expect 0 propose Write "$WT/ai/changes/c-1/specs/new/demo.md"
expect 2 propose Write "$WT/src/a.ts" "autopilot: src/a.ts is outside what the propose step may write"
expect 2 propose Edit "$WT/src/a.ts" "end with NEEDS HUMAN if the change needs it"
expect 2 propose Write "$WT/ai/changes/c-2/proposal.md"
# apply: code yes; another change, ai/specs, protected no
expect 0 apply Edit "$WT/src/a.ts"
expect 0 apply MultiEdit "$WT/src/new/b.ts"
expect 0 apply Write "$WT/ai/changes/c-1/tasks.md"
expect 2 apply Write "$WT/ai/changes/c-2/tasks.md" "another change's directory"
expect 2 apply Write "$WT/ai/specs/demo.md"
expect 2 apply Write "$WT/.gitlab-ci.yml" "protected_paths: .gitlab-ci.yml"
expect 2 apply Edit "$WT/db/migrations/003.sql" "protected_paths: **/migrations/**"
expect 2 apply Write "$WT/.claude/settings.json"
expect 2 apply Write "$WT/ai/autopilot.conf"
# verify: verification.md and tasks.md
expect 0 verify Write "$WT/ai/changes/c-1/verification.md"
expect 0 verify Edit "$WT/ai/changes/c-1/tasks.md"
expect 2 verify Edit "$WT/src/a.ts" "outside what the verify step may write"
expect 2 verify NotebookEdit "$WT/nb.ipynb"
# every step: .autopilot/ is read-only, a path outside the worktree is never writable
expect 2 apply Write "$WT/.autopilot/issue.md" ".autopilot/ is read-only"
expect 2 propose Edit "$WT/.autopilot/answers.md"
expect 2 apply Write "$T/outside.txt" "a path outside the worktree"
expect 2 apply Write "$WT/../outside.txt"
expect 2 apply Write "/etc/hosts"
# a relative path resolves against the call's cwd
expect 0 apply Write "src/rel.ts"
expect 2 propose Write "src/rel.ts"
# no step named (e.g. an eval with REGENT_AUTOPILOT=1): only the every-step rules
expect 0 '' Write "$WT/src/a.ts"
expect 2 '' Write "$WT/.env" "outside what an autopilot session may write"
# the protected list comes from the runner's environment when it sets one
GUARD_ENV="REGENT_AUTOPILOT_PROTECTED_PATHS=src/secret/**"
expect 0 apply Write "$WT/.gitlab-ci.yml"
expect 2 apply Write "$WT/src/secret/key.ts" "protected_paths: src/secret/**"
GUARD_ENV=""
# the SDD directory: REGENT_SDD_DIR (the runner exports its own), else dir of the worktree's .claude/regent.conf
GUARD_ENV="REGENT_SDD_DIR=docs/sdd"
expect 0 propose Write "$WT/docs/sdd/changes/c-1/proposal.md"
expect 2 propose Write "$WT/ai/changes/c-1/proposal.md" "propose writes docs/sdd/changes/c-1/ only"
expect 2 apply Write "$WT/docs/sdd/specs/demo.md" "apply does not write docs/sdd/specs/"
GUARD_ENV=""
mkdir -p "$WT/.claude" && printf 'dir=.sdd\n' > "$WT/.claude/regent.conf"
expect 0 verify Write "$WT/.sdd/changes/c-1/verification.md"
expect 2 verify Write "$WT/ai/changes/c-1/verification.md"
rm -f "$WT/.claude/regent.conf"
# CLAUDE_PROJECT_DIR is the root when set
json=$(jq -cn --arg p "$WT/src/a.ts" '{tool_name: "Write", tool_input: {file_path: $p}}')
printf '%s' "$json" | (cd "$T" && CLAUDE_PROJECT_DIR="$WT" REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_STEP=apply REGENT_AUTOPILOT_CHANGE=c-1 "$BASH" "$HOOK") >/dev/null 2>&1
[ $? -eq 0 ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL: CLAUDE_PROJECT_DIR as the root"; }
# no file path in the input → allowed
printf '{"tool_name":"Write","tool_input":{}}' | (cd "$WT" && REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_STEP=propose "$BASH" "$HOOK") >/dev/null 2>&1
[ $? -eq 0 ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL: no file_path"; }

# silent and allowing without REGENT_AUTOPILOT=1 — whatever the step variables say
for v in "" 0 true; do
  json=$(jq -cn --arg p "$WT/.gitlab-ci.yml" '{tool_name: "Write", tool_input: {file_path: $p}}')
  out=$(printf '%s' "$json" | (cd "$WT" && env -u REGENT_AUTOPILOT ${v:+REGENT_AUTOPILOT=$v} REGENT_AUTOPILOT_STEP=propose \
    REGENT_AUTOPILOT_CHANGE=c-1 "$BASH" "$HOOK") 2>&1); code=$?
  [ "$code" -eq 0 ] && [ -z "$out" ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL: REGENT_AUTOPILOT='$v' → code $code, output '$out'"; }
done
# ... and without reading its input (an interactive session pays nothing): no jq call, no stdin needed
out=$( (cd "$WT" && env -u REGENT_AUTOPILOT PATH=/nonexistent "$BASH" "$HOOK" < /dev/null) 2>&1); code=$?
[ "$code" -eq 0 ] && [ -z "$out" ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL: not autopilot, no PATH → code $code '$out'"; }

# registered in the plugin's hooks for the write tools
HJ="$(cd "$(dirname "$0")" && pwd)/../../hooks/hooks.json"
jq -e '.hooks.PreToolUse[] | select(.matcher == "Write|Edit|MultiEdit|NotebookEdit") | .hooks[] | select(.command | test("scripts/hooks/autopilot-guard\\.sh"))' "$HJ" >/dev/null \
  && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL: autopilot-guard.sh not registered in hooks/hooks.json"; }

echo "autopilot-guard.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
