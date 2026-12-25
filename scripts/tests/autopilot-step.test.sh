#!/usr/bin/env bash
# Tests for scripts/autopilot/step.sh through `autopilot.sh step` — a fixture project with a local bare repo as
# origin, a fake `claude` first on PATH that edits files in its cwd (the worktree), commits and prints stream-json
# ending in a `type: result` line. No network, no real claude.
# Usage: bash scripts/tests/autopilot-step.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-step-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)               # a TMPDIR ending in / gives "//" — the paths below are compared as text
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-step.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
RESET=$(( NOW + 3600 ))
H="$T/aphome"
LF="$T/limits.json"
LEDGER="$H/ledger.tsv"
mkdir -p "$T/home" "$T/bin" "$T/sc"
# a HOME of its own: an identity, and no global excludes (a machine that ignores ai/ would hide the fixtures)
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"

# lib.sh — sourced by the fake claude (cwd = the worktree) and by the tests: mkchange writes a change that
# passes `sdd-check.sh change` and commits it
cat > "$T/lib.sh" <<'EOF'
# mkchange <change> <Status> <done> <total>
mkchange() {
  local c=$1 st=$2 d=$3 n=$4 i box dir
  dir="ai/changes/$c"
  mkdir -p "$dir/specs" src
  printf '# Proposal: %s\n\n## Metadata\n\n| Field | Value |\n|-------|-------|\n| Type | feature |\n| Status | %s |\n\n## Decisions and assumptions\n\n| Date | Kind | Question | Answer |\n|------|------|----------|--------|\n| 2026-11-16 | ASSUMPTION (autopilot) | name | demo — rejected: other (why) |\n' "$c" "$st" > "$dir/proposal.md"
  printf '# Design: %s\n\n### Affected Files\n\n| Layer | Changes | Files |\n|-------|---------|-------|\n| Domain | demo | `src/a.ts`, `src/` |\n' "$c" > "$dir/design.md"
  printf '# Spec: demo — Delta for %s\n\n## ADDED\n\n### REQ-001: Demo\n\n**Acceptance Criteria:**\n- [ ] AC-1: it works\n' "$c" > "$dir/specs/demo.md"
  { printf '# Tasks: %s\n\n## Implementation\n' "$c"
    i=1
    while [ "$i" -le "$n" ]; do
      box=' '; [ "$i" -le "$d" ] && box=x
      printf -- '- [%s] T-0%s: [BE] step %s — REQ-001/AC-1 — files: src/a.ts — verification: test REQ-001/AC-1\n' "$box" "$i" "$i"
      i=$((i + 1))
    done
    printf -- '\n---\nTotal: %s tasks | Size: S\n' "$n"; } > "$dir/tasks.md"
  [ -f src/a.ts ] || echo 'export const a = 1;' > src/a.ts
  git add -f "$dir/proposal.md" "$dir/design.md" "$dir/specs/demo.md" "$dir/tasks.md" src/a.ts >/dev/null
  git commit -q -m "docs: change $c $st $d/$n" >/dev/null
}
# verification <change> <PASS|FAIL> [security stage status, default ✅]: verification.md at HEAD, committed
verification() {
  printf '# Verification: %s\n\nVerdict: %s\nDate: 2026-11-16\nCommit HEAD: %s\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 6 | Security Review | %s |\n' "$1" "$2" "$(git rev-parse HEAD)" "${3:-✅}" > "ai/changes/$1/verification.md"
  git add -f "ai/changes/$1/verification.md" >/dev/null
  git commit -q -m "docs: verify $1" >/dev/null
}
EOF

# fake claude: logs its arguments and the environment it sees, prints an init line, runs $FAKE_SCENARIO
cat > "$T/bin/claude" <<EOF
#!/bin/bash
echo "ARGS \$*" >> "$T/claude.calls"
echo "ENV autopilot=\${REGENT_AUTOPILOT:-unset} autonomy=\${REGENT_AUTOPILOT_AUTONOMY:-unset} size=\${REGENT_AUTOPILOT_MAX_SIZE:-unset} api=\${ANTHROPIC_API_KEY:-unset} tracker=\${REGENT_TRACKER_TOKEN:-unset} trello=\${REGENT_TRELLO_KEY:-unset} projdir=\${CLAUDE_PROJECT_DIR:-unset}" >> "$T/claude.calls"
echo "PWD \$PWD" >> "$T/claude.calls"
echo "JIRA email=\${REGENT_JIRA_EMAIL:-unset}" >> "$T/claude.calls"
echo "NOTIFY \${REGENT_NOTIFY_COMMAND:-unset}" >> "$T/claude.calls"
echo "DASH \${REGENT_DASHBOARD:-unset}" >> "$T/claude.calls"
printf '%s\0' "\$@" > "$T/claude.argv"   # the last session's argv, one NUL-terminated word each (E15's comparison)
echo "PROFILE step=\${REGENT_AUTOPILOT_STEP:-unset} change=\${REGENT_AUTOPILOT_CHANGE:-unset} protected=\${REGENT_AUTOPILOT_PROTECTED_PATHS:-unset}" >> "$T/claude.calls"
C=\$(printf '%s' "\$2" | awk '{ print \$2 }')
. "$T/lib.sh"
rl() { printf '{"type":"rate_limit_event","rate_limit_info":{"status":"%s","unifiedWindows":{"five_hour":{"utilization":0.3,"resetsAt":$RESET,"status":"%s"}}}}\n' "\$1" "\$1"; }
# result <subtype> <cost> <text> [permission_denials json]
result() {
  jq -cn --arg s "\$1" --argjson c "\$2" --arg t "\$3" --argjson d "\${4:-[]}" \
    '{type: "result", subtype: \$s, is_error: (\$s != "success"), total_cost_usd: \$c, session_id: "sess-1",
      result: (if \$s == "success" then \$t else null end),
      errors: (if \$s == "success" then [] else ["Reached maximum budget (3)"] end), permission_denials: \$d}'
}
echo '{"type":"system","subtype":"init"}'
. "\$FAKE_SCENARIO"
EOF
chmod +x "$T/bin/claude"

# origin (bare) and the project, cloned from it
git init -q --bare "$T/origin.git"
P="$T/proj"
git clone -q "$T/origin.git" "$P" 2>/dev/null
mkdir -p "$P/ai/docs"
echo "# Architecture" > "$P/ai/docs/architecture.md"
echo "demo" > "$P/README.md"
# src/a.ts exists before any session: mkchange in a propose session then writes inside ai/changes/<change>/ only
mkdir -p "$P/src"; echo 'export const a = 1;' > "$P/src/a.ts"
git -C "$P" add -f README.md ai/docs/architecture.md src/a.ts
git -C "$P" commit -q -m init
git -C "$P" push -q origin master 2>/dev/null
echo "Add a ping endpoint" > "$T/issue.md"
WTROOT="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)/wt"

# conf [lines…]: the fixture config; autonomy = mr unless a line sets it
conf() {
  local a="autonomy = mr"
  case "$*" in *autonomy*) a="# autonomy below" ;; esac
  printf '%s\n' "enabled = true" "$a" "budget.per_step_usd = 3" "budget.per_task_usd = 10" "budget.five_hour_usd = 100" \
    "attempts.max = 2" "$@" > "$P/ai/autopilot.conf"
}
conf

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_file() { [ -e "$1" ] && ok || bad "missing file $1"; }
expect_nofile() { [ -e "$1" ] && bad "unexpected file $1" || ok; }

# scenario <name> <body>: the fake claude's behavior
scenario() { printf '%s\n' "$2" > "$T/sc/$1.sh"; SC="$T/sc/$1.sh"; }
SC=/dev/null
# step <args…>: autopilot.sh step in the project, the secrets set in the caller's environment
step() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" FAKE_SCENARIO="$SC" \
    ANTHROPIC_API_KEY=sk-secret-api REGENT_TRACKER_TOKEN=secret-tracker REGENT_TRELLO_KEY=secret-trello \
    REGENT_JIRA_EMAIL=secret-jira@example.com REGENT_NOTIFY_COMMAND=secret-notify-cmd CLAUDE_PROJECT_DIR=/elsewhere ${STEP_ENV:-} "$BASH" "$AP" step "$@" 2>&1)
  code=$?
}
# in_wt <change> <shell code>: run code in the change's worktree with lib.sh loaded
in_wt() { (cd "$WTROOT/$1" && . "$T/lib.sh" && eval "$2") >/dev/null 2>&1; }
report_of() { printf '%s\n' "$out" | awk '$1 == "OUTCOME" { print $4 }' | tail -n 1; }
calls() { cat "$T/claude.calls" 2>/dev/null | grep -c '^ARGS' | tr -d ' '; }

# ---------------------------------------------------------------- dry run
name="dry-run: a new change — worktree path, next step, command line; nothing runs"
rm -f "$T/claude.calls"
step T-1 t-1-dry --dry-run
expect_code 0
expect_has "worktree: $WTROOT/t-1-dry (regent/t-1-dry, not created yet)"
expect_has "next: propose"
expect_has "--permission-prompts none"
expect_has "--max-budget-usd 3.00"
expect_has "--output-format stream-json --verbose"
expect_has "REGENT_AUTOPILOT=1"
expect_has "-u REGENT_TRACKER_TOKEN"
expect_has "-u REGENT_NOTIFY_COMMAND"
expect_not "secret-tracker"
expect_not "sk-secret-api"
[ "$(calls)" = 0 ] && ok || bad "claude was called"
expect_nofile "$WTROOT/t-1-dry"
git -C "$P" show-ref -q --verify refs/heads/regent/t-1-dry && bad "branch created" || ok

name="per-task left below per_step caps --max-budget-usd (dry-run line and the session's argv)"
# 8.75 of budget.per_task_usd = 10 spent, 8 days ago (outside the 7-day window): $1.25 left, per_step is 3
mkdir -p "$H"
printf '%s\tproj\tT-90\tpropose\t5.25\ts\t-\n%s\tproj\tT-90\tverify\t3.5\ts\n' $((NOW - 8 * 86400)) $((NOW - 8 * 86400)) >> "$LEDGER"
step T-90 t-90-cap --dry-run
expect_code 0
expect_has 'budget: $1.25 (per_step $3, remaining $'
expect_has ': ok, task left $1.25)'
expect_has "--max-budget-usd 1.25"
rm -f "$T/claude.calls"
scenario capped 'mkchange "$C" Approved 0 1; result success 0.5 "AUTOPILOT: DONE"'
step T-90 t-90-cap --issue "$T/issue.md"
expect_code 0
expect_has 'INFO budget: $1.25 (per_step $3, remaining $'
expect_has 'INFO session: /regent:propose t-90-cap'
grep '^ARGS' "$T/claude.calls" | grep -qF -- '--max-budget-usd 1.25' && ok || { out=$(cat "$T/claude.calls"); bad "the session's --max-budget-usd is not 1.25"; }
name="per_step stays the cap while more than it is left of the task"
step T-91 t-91-cap --dry-run
expect_has 'budget: $3.00 (per_step $3, remaining $'
expect_has 'task left $10.00)'

name="usage errors"
step T-1 BAD_NAME; expect_code 2; expect_has "change name"
step T-1 t-1-x --tasks abc; expect_code 2
step T-1 t-1-x --type epic; expect_code 2
step T-1 t-1-x --bogus; expect_code 2

# ---------------------------------------------------------------- propose
name="propose, autonomy mr: Approved proposal → advanced; env and worktree"
rm -f "$T/claude.calls"
scenario propose-mr 'mkchange "$C" Approved 0 2; rl allowed; result success 0.5 "Proposal approved.
AUTOPILOT: DONE"'
# REGENT_DASHBOARD=1: the runner's own switch on, the session still gets 0
STEP_ENV="REGENT_DASHBOARD=1 REGENT_BOARDS=$T/boards"
step T-1 t-1-demo --issue "$T/issue.md"
STEP_ENV=""
expect_code 0
expect_has "OUTCOME advanced propose "
expect_has "INFO worktree $WTROOT/t-1-demo on regent/t-1-demo"
expect_file "$WTROOT/t-1-demo/.autopilot/issue.md"
grep -q '^ENV autopilot=1 autonomy=mr size=M api=unset tracker=unset trello=unset projdir=unset$' "$T/claude.calls" && ok \
  || { out=$(cat "$T/claude.calls"); bad "claude env"; }
grep -q "^PWD $WTROOT/t-1-demo\$" "$T/claude.calls" && ok || { out=$(cat "$T/claude.calls"); bad "claude cwd"; }
# the session builds no board of its own for the worktree (the project's board shows its change)
grep -q '^DASH 0$' "$T/claude.calls" && ok || { out=$(cat "$T/claude.calls"); bad "claude REGENT_DASHBOARD=0"; }
grep -q '^JIRA email=unset$' "$T/claude.calls" && ! grep -qF secret-jira "$T/claude.calls" && ok \
  || { out=$(cat "$T/claude.calls"); bad "REGENT_JIRA_EMAIL reached the session (E17: a runner secret)"; }
grep -q '^NOTIFY unset$' "$T/claude.calls" && ! grep -qF secret-notify-cmd "$T/claude.calls" && ok \
  || { out=$(cat "$T/claude.calls"); bad "REGENT_NOTIFY_COMMAND reached the session (the command may name a topic or a secret)"; }
grep -qF -- '-p /regent:propose t-1-demo — unattended; the request is in .autopilot/issue.md --output-format stream-json --verbose --permission-mode dontAsk' "$T/claude.calls" && ok \
  || { out=$(cat "$T/claude.calls"); bad "claude args"; }
grep -qF -- '--max-budget-usd 3.00' "$T/claude.calls" && ok || bad "budget flag"
ROOT=$(cd "$HERE/../.." && pwd)
grep -qF -- "--allowedTools Read,Write,Edit,Grep,Glob,Task,Bash(make:*),Bash(git:*),Bash(npm:*),Bash(ls:*),Bash(cat:*),Bash(wc:*),Bash(head:*),Bash(tail:*),Bash(grep:*),Bash(sort:*),Bash(diff:*),Bash(mkdir:*),Bash(regent-sdd-check:*),Bash(bash $ROOT/scripts/sdd-check.sh:*) --permission-prompts none" "$T/claude.calls" && ok \
  || { out=$(cat "$T/claude.calls"); bad "allowedTools without the sdd-check grants"; }

name="sdd-check grants follow REGENT_AUTOPILOT_PLUGIN_DIR and are added to a user's own allowed_tools"
conf "allowed_tools = Read"
mkdir -p "$T/plugin"
STEP_ENV="REGENT_AUTOPILOT_PLUGIN_DIR=$T/plugin"
step T-1 t-1-grant --dry-run
STEP_ENV=""
expect_has "--allowedTools 'Read,Bash(regent-sdd-check:*),Bash(bash $T/plugin/scripts/sdd-check.sh:*)'"
expect_has "--plugin-dir $T/plugin"
conf
ls "$WTROOT/t-1-demo/.autopilot/"propose-*.jsonl >/dev/null 2>&1 && ok || bad "no .jsonl"
ls "$WTROOT/t-1-demo/.autopilot/"propose-*.log >/dev/null 2>&1 && ok || bad "no .log"
[ -z "$(git -C "$WTROOT/t-1-demo" status --porcelain)" ] && ok || bad ".autopilot/ not excluded"
grep -qxF '.autopilot/' "$P/.git/info/exclude" && ok || bad "info/exclude"
awk -F '\t' '$3 == "T-1" && $4 == "propose" && $5 == "0.500000" && $6 == "sess-1"' "$LEDGER" | grep -q . && ok || { out=$(cat "$LEDGER"); bad "ledger line"; }
jq -e '.five_hour.used_percentage == 30' "$LF" >/dev/null 2>&1 && ok || bad "snapshot not written from the stream"
step T-1 t-1-demo --dry-run; expect_has "next: apply"

name="propose, autonomy spec: Draft → advanced, then the runner step spec-review"
conf "autonomy = spec"
scenario propose-spec 'mkchange "$C" Draft 0 2; result success 0.4 "Draft left for review.
AUTOPILOT: DONE"'
step T-2 t-2-spec --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "
grep -q 'autonomy=spec' "$T/claude.calls" && ok || bad "autonomy=spec not exported"
rm -f "$T/claude.calls"
step T-2 t-2-spec
expect_code 0; expect_has "OUTCOME spec-review spec-review "
[ "$(calls)" = 0 ] && ok || bad "a runner step started claude"
conf

name="propose: NEEDS HUMAN final line → needs-human with the section as the report"
scenario nh 'result success 0.3 "Challenge done.

## NEEDS HUMAN
1. Who may delete a ping? — recommended: admins only (least privilege); alternative: everyone

AUTOPILOT: NEEDS HUMAN"'
step T-3 t-3-nh --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "## NEEDS HUMAN"; expect_has "Who may delete a ping?"; expect_not "AUTOPILOT:"; expect_not "Challenge done."

name="a step that did not advance lists the stream's permission_denied events (a subagent's too)"
scenario nhdenied 'echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"tu-9\",\"name\":\"Write\",\"input\":{\"file_path\":\"/w/ai/changes/x/proposal.md\"}}]}}"
echo "{\"type\":\"system\",\"subtype\":\"permission_denied\",\"tool_name\":\"Write\",\"tool_use_id\":\"tu-9\",\"agent_id\":\"a1\"}"
result success 0.2 "## NEEDS HUMAN
1. Allow Write? — recommended: yes
AUTOPILOT: NEEDS HUMAN"'
step T-3b t-3b-nhd --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "Denied tool calls in this session"; expect_has "- Write: /w/ai/changes/x/proposal.md"

name="propose with answers: the prompt names them, they are used up after the session"
printf 'admins only\n' > "$WTROOT/t-3-nh/.autopilot/answers.md"
step T-3 t-3-nh --dry-run; expect_has "next: propose"; expect_has "and the answers in .autopilot/answers.md"
scenario answers 'mkchange "$C" Approved 0 1; result success 0.3 "AUTOPILOT: DONE"'
step T-3 t-3-nh
expect_code 0; expect_has "OUTCOME advanced propose "
expect_nofile "$WTROOT/t-3-nh/.autopilot/answers.md"
ls "$WTROOT/t-3-nh/.autopilot/"answers-*.used.md >/dev/null 2>&1 && ok || bad "answers not kept as used"

name="apply and verify with answers: the prompt names them, they are used up after the session"
git -C "$P" worktree add -q -b regent/n-answers "$WTROOT/n-answers" master 2>/dev/null
in_wt n-answers 'mkchange n-answers Approved 0 1'; mkdir -p "$WTROOT/n-answers/.autopilot"
printf 'admins only\n' > "$WTROOT/n-answers/.autopilot/answers.md"
step T-3c n-answers --dry-run; expect_has "next: apply"; expect_has "answers to the last NEEDS HUMAN: .autopilot/answers.md"
scenario ansapply 'sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; git commit -qam "feat: T-01"; result success 0.3 "AUTOPILOT: DONE"'
step T-3c n-answers
expect_has "OUTCOME advanced apply "
expect_nofile "$WTROOT/n-answers/.autopilot/answers.md"
printf 'no tests for the log\n' > "$WTROOT/n-answers/.autopilot/answers.md"
step T-3c n-answers --dry-run; expect_has "next: verify"; expect_has "answers to the last NEEDS HUMAN: .autopilot/answers.md"
rm -f "$WTROOT/n-answers/.autopilot/answers.md"

name="permission_denials → needs-human listing the denied calls"
scenario denied 'mkchange "$C" Approved 0 1; result success 0.2 "AUTOPILOT: DONE" "[{\"tool_name\":\"Bash\",\"tool_use_id\":\"x\",\"tool_input\":{\"command\":\"curl https://example.invalid\"}}]"'
step T-4 t-4-deny --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "- Bash: curl https://example.invalid"; expect_has "allowed_tools"

name="subtype error_max_budget_usd → retry, attempt counted"
scenario budget 'result error_max_budget_usd 3.04 ""'
step T-5 t-5-budget --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME retry propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "error_max_budget_usd"; expect_has "attempt 1 of 2"
out=$(cat "$WTROOT/t-5-budget/.autopilot/attempts"); [ "$out" = "propose	1" ] && ok || bad "attempts file"

name="limit text in stderr → limit, limit-until written, attempts unchanged"
scenario limit 'echo "You have hit your session limit · resets 5pm" >&2; rl allowed; exit 1'
step T-5 t-5-budget
expect_code 12; expect_has "OUTCOME limit propose "
expect_file "$H/limit-until"
out=$(cat "$H/limit-until"); [ "$out" = "$RESET" ] && ok || bad "limit-until is not the snapshot reset"
out=$(cat "$WTROOT/t-5-budget/.autopilot/attempts"); [ "$out" = "propose	1" ] && ok || bad "attempts changed by a limit"
name="limit-until in the future → the next step exits 12 before any session"
rm -f "$T/claude.calls"
step T-5 t-5-budget; expect_code 12; expect_has "limit-hit"
[ "$(calls)" = 0 ] && ok || bad "claude called during a limit"
rm -f "$H/limit-until"

name="the five-hour limit's own words, without a rate_limit_event → limit, not a counted attempt"
scenario limit5h 'echo "You'"'"'ve hit your 5-hour limit · resets 5:20pm (Europe/Warsaw)" >&2; exit 1'
step T-5 t-5-budget
expect_code 12; expect_has "OUTCOME limit propose "
out=$(cat "$WTROOT/t-5-budget/.autopilot/attempts"); [ "$out" = "propose	1" ] && ok || bad "attempts changed by a limit"
rm -f "$H/limit-until"

name="a rate_limit_event whose status is not allowed → limit"
scenario rejected 'rl rejected; result success 0.1 "AUTOPILOT: DONE"'
step T-6 t-6-rl --issue "$T/issue.md"
expect_code 12; expect_has "OUTCOME limit propose "
expect_file "$H/limit-until"
rm -f "$H/limit-until"

name="a rejected seven_day event → limit-until = the seven_day reset (not the five-hour one)"
ev=$(printf '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","unifiedWindows":{"five_hour":{"utilization":0.3,"resetsAt":%s,"status":"allowed"},"seven_day":{"utilization":1.0,"resetsAt":%s,"status":"rejected"}}}}' "$RESET" "$((RESET + 86400))")
scenario weekly "echo '$ev'; result success 0.1 'AUTOPILOT: DONE'"
step T-6 t-6-rl --issue "$T/issue.md"
expect_code 12; expect_has "OUTCOME limit propose "
out=$(cat "$H/limit-until" 2>/dev/null); [ "$out" = "$((RESET + 86400))" ] && ok || bad "limit-until $out is not the seven_day reset"
rm -f "$H/limit-until" "$LF"   # the stream wrote a snapshot at 100 % weekly

name="a rate_limit_event with status allowed_warning is not a limit stop (the snapshot thresholds handle it)"
scenario warning 'mkchange "$C" Approved 0 1; rl allowed_warning; result success 0.1 "AUTOPILOT: DONE"'
step T-6b t-6b-warn --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "; expect_nofile "$H/limit-until"

name="a session whose text talks about rate limiting is not a limit stop"
scenario ratetext 'mkchange "$C" Approved 0 1; result success 0.1 "Added rate limiting to the API.
AUTOPILOT: DONE"'
step T-7 t-7-rate --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "; expect_nofile "$H/limit-until"

name="unchanged state twice → retry, then needs-human (attempts.max = 2)"
scenario noop 'result success 0.1 "Nothing to do.
AUTOPILOT: DONE"'
step T-8 t-8-noop --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME retry propose "
step T-8 t-8-noop
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "did not advance in 2 attempts"; expect_has "no ai/changes/t-8-noop/proposal.md"

name="AUTOPILOT: FAILED → attempt counted"
scenario failedline 'result success 0.1 "Tests stayed red in T-01.
AUTOPILOT: FAILED"'
step T-9 t-9-fail --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME retry propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "Tests stayed red"

name="uncommitted files → failed"
scenario dirty 'mkchange "$C" Approved 0 1; echo wip > "ai/changes/$C/wip.md"; result success 0.1 "AUTOPILOT: DONE"'
step T-10 t-10-dirty --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME failed propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "ai/changes/t-10-dirty/wip.md"
expect_has "Removing the label sets them aside on "

name="per-task budget exceeded by the step → failed"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$NOW" proj T-11 propose 9.80 s0 >> "$LEDGER"
scenario costly 'mkchange "$C" Approved 0 1; result success 0.5 "AUTOPILOT: DONE"'
step T-11 t-11-cost --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME failed propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "budget.per_task_usd"
name="per-task budget already spent → failed before any session"
rm -f "$T/claude.calls"
step T-11 t-11-cost
expect_code 3; expect_has "OUTCOME failed apply "
[ "$(calls)" = 0 ] && ok || bad "claude called over the per-task budget"

name="a process the session left running ends with it (a dev server of the smoke check)"
scenario left "sleep 300 & echo \$! > '$T/left.pid'"
step T-19 t-19-left --issue "$T/issue.md"
i=0; while kill -0 "$(cat "$T/left.pid")" 2>/dev/null && [ $i -lt 30 ]; do i=$((i + 1)); sleep 0.1; done
[ -s "$T/left.pid" ] && ! kill -0 "$(cat "$T/left.pid")" 2>/dev/null && ok || { bad "the process is still running"; kill "$(cat "$T/left.pid")"; }

name="hard timeout kills the session's process group → retry"
scenario hang 'sleep 30 & sleep 30'
STEP_ENV="REGENT_AUTOPILOT_STEP_TIMEOUT=1"
t0=$(date +%s)
step T-12 t-12-hang --issue "$T/issue.md"
STEP_ENV=""
[ $(( $(date +%s) - t0 )) -lt 20 ] && ok || bad "the timeout did not stop the session"
expect_code 3; expect_has "OUTCOME retry propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "killed after 1 s"

name="kill switch → exit 11, nothing runs"
mkdir -p "$H"; : > "$H/STOP"; rm -f "$T/claude.calls"
step T-13 t-13-stop --issue "$T/issue.md"
expect_code 11; [ "$(calls)" = 0 ] && ok || bad "claude called under the kill switch"
rm -f "$H/STOP"

name="setup_cmd failure → needs-human with its output"
conf "setup_cmd = echo installing; exit 3"
step T-14 t-14-setup --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human setup "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "installing"
conf

# ---------------------------------------------------------------- next_step, every row
name="next_step: every row of the table"
mk() { git -C "$P" worktree add -q -b "regent/$1" "$WTROOT/$1" master 2>/dev/null; mkdir -p "$WTROOT/$1/.autopilot"; }
nx() { step T-20 "$1" --dry-run ${2:-};printf '%s\n' "$out" | sed -n 's/^next: \([a-z-]*\).*/\1/p'; }
mk n-propose;                                                 [ "$(nx n-propose)" = propose ] && ok || bad "propose row"
mk n-park;    in_wt n-park 'mkchange n-park Draft 0 1';        [ "$(nx n-park)" = park ] && ok || bad "Draft + mr → park"
conf "autonomy = spec";                                        [ "$(nx n-park)" = spec-review ] && ok || bad "Draft + spec → spec-review"
                                                               [ "$(nx n-park --approved)" = approve ] && ok || bad "Draft + approved → approve"
conf
mk n-apply;   in_wt n-apply 'mkchange n-apply Approved 1 2';   [ "$(nx n-apply)" = apply ] && ok || bad "open tasks → apply"
mk n-verify;  in_wt n-verify 'mkchange n-verify Approved 2 2'; [ "$(nx n-verify)" = verify ] && ok || bad "no verification → verify"
in_wt n-verify 'verification n-verify FAIL';                    [ "$(nx n-verify)" = verify ] && ok || bad "FAIL → verify"
mk n-deliver; in_wt n-deliver 'mkchange n-deliver Approved 2 2; verification n-deliver PASS'
                                                               [ "$(nx n-deliver)" = deliver ] && ok || bad "PASS, no drift → deliver"
in_wt n-deliver 'echo "export const a = 2;" > src/a.ts; git commit -qam drift'
                                                               [ "$(nx n-deliver)" = verify ] && ok || bad "PASS with drift → verify"
mk n-rej;     in_wt n-rej 'mkchange n-rej Rejected 0 1';       [ "$(nx n-rej)" = park ] && ok || bad "Rejected → park"

name="runner steps: deliver and park print their outcome without a session"
rm -f "$T/claude.calls"
in_wt n-deliver 'verification n-deliver PASS'
step T-20 n-deliver; expect_code 0; expect_has "OUTCOME deliver deliver "
step T-20 n-park; expect_code 3; expect_has "OUTCOME needs-human park "
[ "$(calls)" = 0 ] && ok || bad "a runner step started claude"

name="apply and verify prompts"
step T-20 n-apply --dry-run --tasks 2; expect_has "/regent:apply n-apply --tasks 2"
step T-20 n-verify --dry-run; expect_has "/regent:verify n-verify"

name="apply advancing: one more task done"
scenario apply 'sed -i.bak "s/^- \[ \] T-02/- [x] T-02/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; git commit -qam "feat: T-02"; result success 1.2 "T-02 done.
AUTOPILOT: DONE"'
step T-20 n-apply
expect_code 0; expect_has "OUTCOME advanced apply "

# ---------------------------------------------------------------- approve
name="approve: Draft + regent-approved → Status Approved, committed"
step T-20 n-park --approved
expect_code 0; expect_has "OUTCOME advanced approve "
grep -q '^| Status | Approved |$' "$WTROOT/n-park/ai/changes/n-park/proposal.md" && ok || bad "Status not Approved"
out=$(git -C "$WTROOT/n-park" log -1 --format=%s); [ "$out" = "docs: approve n-park" ] && ok || bad "approve commit"

name="approve_change refuses a status that is not exactly Draft"
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '
  . "$1"; config_load >/dev/null; worktree_path n-apply; approve_change n-apply' _ "$AP" 2>&1); code=$?
expect_code 1; expect_has "not exactly Draft"
in_wt n-rej 'sed -i.bak "s/| Status | Rejected |/| Status | Draft (pending) |/" ai/changes/n-rej/proposal.md; rm -f ai/changes/n-rej/proposal.md.bak; git commit -qam x'
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '
  . "$1"; config_load >/dev/null; worktree_path n-rej; approve_change n-rej' _ "$AP" 2>&1); code=$?
expect_code 1; expect_has "not exactly Draft"
git -C "$WTROOT/n-rej" log -1 --format=%s | grep -q '^docs: approve' && bad "committed an approval" || ok

# ---------------------------------------------------------------- an existing remote branch
name="worktree: an existing remote branch is checked out"
git -C "$P" worktree add -q -b regent/t-30-remote "$T/tmpwt" master 2>/dev/null
(cd "$T/tmpwt" && . "$T/lib.sh" && mkchange t-30-remote Draft 0 1 && git push -q origin regent/t-30-remote 2>/dev/null)
git -C "$P" worktree remove --force "$T/tmpwt"; git -C "$P" branch -q -D regent/t-30-remote
conf "autonomy = spec"
step T-30 t-30-remote
expect_code 0; expect_has "OUTCOME spec-review spec-review "
[ -f "$WTROOT/t-30-remote/ai/changes/t-30-remote/proposal.md" ] && ok || bad "remote branch not checked out"
conf

# ---------------------------------------------------------------- step profiles (paths.sh)
name="profile env: the session sees its step, change and protected_paths"
conf "protected_paths = infra/**,.env*"
rm -f "$T/claude.calls"
scenario prof 'mkchange "$C" Approved 0 1; result success 0.1 "AUTOPILOT: DONE"'
step T-40 t-40-prof --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "
grep -qxF 'PROFILE step=propose change=t-40-prof protected=infra/**,.env*' "$T/claude.calls" && ok \
  || { out=$(cat "$T/claude.calls"); bad "profile env"; }
step T-40 t-40-prof --dry-run
expect_has "REGENT_AUTOPILOT_STEP=apply"; expect_has "REGENT_AUTOPILOT_CHANGE=t-40-prof"
conf

name="propose that commits a source file → needs-human naming the file and the rule; the branch keeps the commit"
scenario propsrc 'mkchange "$C" Approved 0 1; echo "export const b = 2;" > src/b.ts; git add src/b.ts; git commit -qm "feat: b"
result success 0.2 "Proposal approved.
AUTOPILOT: DONE"'
step T-41 t-41-src --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has '- `src/b.ts` — propose writes ai/changes/t-41-src/ only'
expect_has "Outcome before this check: advanced."
expect_has "is not pushed"
expect_not "ai/changes/t-41-src/proposal.md"
expect_file "$WTROOT/t-41-src/.autopilot/scope-violation"
git -C "$WTROOT/t-41-src" log -1 --format=%s | grep -q '^feat: b$' && ok || bad "the step's commit was not left on the branch"

name="the next run after a person's go clears the marker (the session is judged on its own changes)"
scenario propsrc2 'result success 0.1 "AUTOPILOT: DONE"'
step T-41 t-41-src --dry-run; expect_has "next: apply"
scenario applyok 'sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; echo "// 1" >> src/a.ts; git commit -qam "feat: T-01"
result success 0.5 "T-01 done.
AUTOPILOT: DONE"'
step T-41 t-41-src
expect_code 0; expect_has "OUTCOME advanced apply "
expect_nofile "$WTROOT/t-41-src/.autopilot/scope-violation"

name="a protected file written through Bash, uncommitted, in apply → needs-human (not failed)"
mk n-prot; in_wt n-prot 'mkchange n-prot Approved 0 2'
scenario applyci 'sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; git commit -qam "feat: T-01"
echo "deploy: {}" > .gitlab-ci.yml
result success 0.5 "T-01 done.
AUTOPILOT: DONE"'
step T-42 n-prot
expect_code 3; expect_has "OUTCOME needs-human apply "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has '- `.gitlab-ci.yml` — protected_paths: .gitlab-ci.yml'
expect_has "Outcome before this check: failed."
expect_has "uncommitted changes"

name="apply writing another change's directory or ai/specs → needs-human"
mk n-other; in_wt n-other 'mkchange n-other Approved 0 2'
scenario applyspec 'sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak
mkdir -p ai/specs; echo "# s" > ai/specs/demo.md; git add -f ai/specs/demo.md; git commit -qam "feat: T-01"
result success 0.5 "AUTOPILOT: DONE"'
step T-43 n-other
expect_code 3; expect_has "OUTCOME needs-human apply "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has '- `ai/specs/demo.md` — apply does not write ai/specs/'

name="a clean apply: code, tests, a root file (scope = warn) and its own tasks.md → advanced, no marker"
mk n-clean; in_wt n-clean 'mkchange n-clean Approved 0 2'
scenario applyclean 'sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak
mkdir -p src/lib test; echo "export const c = 3;" > src/lib/c.ts; echo "test" > test/c.test.ts; echo "{}" > package.json
git add src/lib/c.ts test/c.test.ts package.json; git commit -qam "feat: T-01"
result success 0.5 "AUTOPILOT: DONE"'
conf "scope = warn"
step T-44 n-clean
conf
expect_code 0; expect_has "OUTCOME advanced apply "
expect_nofile "$WTROOT/n-clean/.autopilot/scope-violation"

name="verify FAIL: verification.md and the Fixes round of tasks.md committed (the unattended verify rule) → advanced; the fixes then run in apply (code allowed there)"
mk n-fix; in_wt n-fix 'mkchange n-fix Approved 2 2'
# the skill commits verification.md by its own path and leaves the appended tasks for the next apply; unattended the
# session commits tasks.md too before the final line (context/autopilot.md, /regent:verify › ## FAIL path)
scenario verifyfail 'printf "\n## Fixes (round 1)\n- [ ] T-09: [BE] fix it — REQ-001/AC-1 — gap: incomplete — verification: test\n" >> ai/changes/$C/tasks.md
verification "$C" FAIL
git commit -q -m "docs: add fixes round 1 of $C" -- ai/changes/$C/tasks.md
result success 0.8 "Verdict FAIL.
AUTOPILOT: DONE"'
step T-45 n-fix
expect_code 0; expect_has "OUTCOME advanced verify "
[ -z "$(git -C "$WTROOT/n-fix" status --porcelain)" ] && ok || bad "the worktree is not clean"
step T-45 n-fix --dry-run; expect_has "next: apply"
scenario applyfix 'sed -i.bak "s/^- \[ \] T-09/- [x] T-09/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; echo "// fixed" >> src/a.ts
git commit -qam "fix: T-09"
result success 0.5 "AUTOPILOT: DONE"'
step T-45 n-fix
expect_code 0; expect_has "OUTCOME advanced apply "
step T-45 n-fix --dry-run; expect_has "next: verify"

name="verify FAIL that leaves the appended Fixes round uncommitted (the interactive skill's way) → failed, tasks.md named"
mk n-fix2; in_wt n-fix2 'mkchange n-fix2 Approved 1 1'
scenario verifyfail2 'printf "\n## Fixes (round 1)\n- [ ] T-09: [BE] fix it — REQ-001/AC-1 — gap: incomplete — verification: test\n" >> ai/changes/$C/tasks.md
verification "$C" FAIL
result success 0.8 "Verdict FAIL.
AUTOPILOT: DONE"'
step T-46 n-fix2
expect_code 3; expect_has "OUTCOME failed verify "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "ai/changes/n-fix2/tasks.md"

# ---------------------------------------------------------------- park rules (rules.sh)
# scenario_apply <name> <extra shell code>: the fake apply ticks the next open task, runs the extra code, commits
# the task list, src/a.ts and the files the extra code may create (explicit paths)
scenario_apply() {
  scenario "$1" 'n=$(grep -m1 -o "^- \[ \] T-0[0-9]" ai/changes/$C/tasks.md | sed "s/.*T-/T-/")
sed -i.bak "s/^- \[ \] $n/- [x] $n/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak
'"$2"'
for f in src/package.json lib/extra.ts; do [ -e "$f" ] && git add -f "$f"; done
git commit -qam "feat: $n"
result success 0.5 "$n done.
AUTOPILOT: DONE"'
}

name="dependencies = park: an apply that adds a dependency → needs-human naming it; the branch is held back"
mk n-dep; in_wt n-dep 'mkchange n-dep Approved 0 2'
scenario_apply applydep 'printf "{ \"dependencies\": { \"evil-pkg\": \"6.6.6\" } }\n" > src/package.json'
step T-50 n-dep
expect_code 3; expect_has "OUTCOME needs-human apply "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has '**Dependencies** (`dependencies = park`)'
expect_has '- dependency change: `src/package.json`:'; expect_has '+ dependencies evil-pkg 6.6.6'
expect_has "Outcome before the park rules: advanced."
expect_has "not pushed"
expect_file "$WTROOT/n-dep/.autopilot/hold-push"
name="… a person removed the label: the same dependency does not park again; the hold is cleared"
scenario_apply applydep2 'echo "// 2" >> src/a.ts'
step T-50 n-dep
expect_code 0; expect_has "OUTCOME advanced apply "; expect_has "the same findings a person already let through"
expect_nofile "$WTROOT/n-dep/.autopilot/hold-push"

name="dependencies = allow: the same change advances"
mk n-dep3; in_wt n-dep3 'mkchange n-dep3 Approved 0 1'
conf "dependencies = allow"
scenario_apply applydep3 'printf "{ \"dependencies\": { \"evil-pkg\": \"6.6.6\" } }\n" > src/package.json'
step T-51 n-dep3
expect_code 0; expect_has "OUTCOME advanced apply "
conf

name="db_tasks = park: an open [DB] task → needs-human before any session, the task listed"
mk n-db; in_wt n-db 'mkchange n-db Approved 0 1; printf -- "- [ ] T-02: [DB] Migration: notes table — REQ-001/AC-1 — verification: up/down/up\n" >> ai/changes/n-db/tasks.md; git commit -qam db'
rm -f "$T/claude.calls"
step T-52 n-db
expect_code 3; expect_has "OUTCOME needs-human apply "
[ "$(calls)" = 0 ] && ok || bad "a session ran before the [DB] park"
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "- T-02: [DB] Migration: notes table"; expect_has "add the regent-approved label"
name="… with regent-approved the apply session runs"
scenario_apply applydb 'echo "// db" >> src/a.ts'
step T-52 n-db --approved
expect_code 0; expect_has "OUTCOME advanced apply "
name="db_tasks = allow: no park"
mk n-db2; in_wt n-db2 'mkchange n-db2 Approved 0 1; printf -- "- [ ] T-02: [DB] Migration — REQ-001/AC-1 — verification: up\n" >> ai/changes/n-db2/tasks.md; git commit -qam db'
conf "db_tasks = allow"
step T-53 n-db2
expect_code 0; expect_has "OUTCOME advanced apply "
conf

name="scope = park: a file outside Affected Files → needs-human naming it"
mk n-scope; in_wt n-scope 'mkchange n-scope Approved 0 1'
scenario_apply applyscope 'mkdir -p lib; echo "x" > lib/extra.ts'
step T-54 n-scope
expect_code 3; expect_has "OUTCOME needs-human apply "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has '**Scope** (`scope = park`)'; expect_has '- `lib/extra.ts`'
expect_nofile "$WTROOT/n-scope/.autopilot/hold-push"
name="scope = warn: the same change advances"
mk n-scope2; in_wt n-scope2 'mkchange n-scope2 Approved 0 1'
conf "scope = warn"
step T-55 n-scope2
expect_code 0; expect_has "OUTCOME advanced apply "
conf

name="security_stage = required: a PASS with the stage N/A is no verdict → retry; the next verify is told"
mk n-sec; in_wt n-sec 'mkchange n-sec Approved 1 1'
scenario verifyna 'verification "$C" PASS "N/A"
result success 0.8 "Verdict PASS.
AUTOPILOT: DONE"'
step T-56 n-sec
expect_code 3; expect_has "OUTCOME retry verify "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "Verdict PASS without the security stage"; expect_has 'is `N/A` in verification.md'
step T-56 n-sec --dry-run
expect_has "next: verify (Verdict PASS without the security stage"
expect_has "/regent:verify n-sec — unattended: the security stage is required"
name="… the re-run with the stage → advanced, then deliver"
scenario verifysec 'verification "$C" PASS
result success 0.8 "Verdict PASS.
AUTOPILOT: DONE"'
step T-56 n-sec
expect_code 0; expect_has "OUTCOME advanced verify "
step T-56 n-sec --dry-run; expect_has "next: deliver"
name="security_stage = conditional: a PASS with the stage N/A counts"
mk n-sec2; in_wt n-sec2 'mkchange n-sec2 Approved 1 1'
conf "security_stage = conditional"
scenario verifyna2 'verification "$C" PASS "N/A"
result success 0.8 "AUTOPILOT: DONE"'
step T-57 n-sec2
expect_code 0; expect_has "OUTCOME advanced verify "
step T-57 n-sec2 --dry-run; expect_has "next: deliver"; expect_not "the security stage is required"
conf

name="verify that edits code → needs-human (/regent:verify sends fixes to apply)"
scenario verifycode 'echo "// sneaky" >> src/a.ts; git commit -qam "fix: in verify"; verification "$C" PASS
result success 0.8 "Verdict PASS.
AUTOPILOT: DONE"'
step T-45 n-fix
expect_code 3; expect_has "OUTCOME needs-human verify "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has '- `src/a.ts` — verify writes ai/changes/n-fix/verification.md and tasks.md only'

# ---------------------------------------------------------------- isolation (E4)
name="isolation: the generated settings.json — deny rules per isolation.deny_read entry, the env file and autopilot.d/, the sandbox, passed to claude"
printf 'DATABASE_URL=postgres://test\n' > "$T/test.env"
conf "test_env_file = $T/test.env" "isolation.network = registry.npmjs.org, *.example.com" \
  "isolation.deny_read = ~/.ssh/**,/etc/secret.key,**/.env*"
rm -f "$T/claude.calls"
# the session sees .env.test (copied before it starts); a missing copy leaves the state as it is
scenario iso '[ -f .env.test ] && mkchange "$C" Approved 0 1
result success 0.5 "AUTOPILOT: DONE"'
step T-60 t-60-iso --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "
expect_has "INFO test_env_file copied to $WTROOT/t-60-iso/.env.test"
S60="$WTROOT/t-60-iso/.autopilot/settings.json"
grep -qF -- "--settings $S60" "$T/claude.calls" && ok || { out=$(cat "$T/claude.calls"); bad "--settings not passed"; }
jq -e . "$S60" >/dev/null 2>&1 && ok || { out=$(cat "$S60" 2>&1); bad "settings.json is not valid JSON"; }
for r in 'Read(~/.ssh/**)' 'Edit(~/.ssh/**)' 'Read(//etc/secret.key)' 'Edit(//etc/secret.key)' 'Read(**/.env*)' 'Edit(**/.env*)' \
         "Read(/$T/none.env)" "Read(/$T/autopilot.d/**)" "Edit(/$T/autopilot.d/**)" "Edit(/$WTROOT/t-60-iso/.autopilot/**)"; do
  jq -e --arg r "$r" '.permissions.deny | index($r)' "$S60" >/dev/null && ok || { out=$(cat "$S60"); bad "deny rule $r missing"; }
done
[ "$(jq -r '.permissions.deny[-1]' "$S60")" = 'Read(!.env.test)' ] && ok || bad "the .env.test carve-out is not the last deny rule"
expect_json() { [ "$(jq -c "$1" "$S60")" = "$2" ] && ok || { out=$(cat "$S60"); bad "$1 is not $2"; }; }
expect_json '.sandbox | [.enabled, .failIfUnavailable, .autoAllowBashIfSandboxed, .allowUnsandboxedCommands]' '[true,true,false,false]'
expect_json '.sandbox.network' '{"allowedDomains":["registry.npmjs.org","*.example.com"],"strictAllowlist":true}'
expect_json '.sandbox.filesystem.allowRead' "[\"$WTROOT/t-60-iso/.env.test\"]"
expect_json '.sandbox.credentials.envVars' '[{"name":"CLAUDE_CODE_OAUTH_TOKEN","mode":"deny"}]'
cmp -s "$T/test.env" "$WTROOT/t-60-iso/.env.test" && ok || bad ".env.test is not the test_env_file"
grep -qxF '.env.test' "$P/.git/info/exclude" && ok || bad ".env.test not in info/exclude"
[ -z "$(git -C "$WTROOT/t-60-iso" status --porcelain)" ] && ok || bad ".env.test shows in git status"
name="isolation: a committed env template stays readable, an uncommitted one and a spelled-out name do not"
git -C "$P" worktree add -q -b regent/n-envt "$WTROOT/n-envt" master 2>/dev/null; mkdir -p "$WTROOT/n-envt/app"
( cd "$WTROOT/n-envt" && echo A=1 > .env.example && echo B=1 > app/.env.sample && echo C=1 > .env.production && git add -f .env.example app/.env.sample .env.production \
  && git commit -qm "chore: env" && echo D=1 > .env.template )
rules_of() { (cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/none.env" "$BASH" -c '. "$1"; config_load >/dev/null || exit 9; WT=$2; isolation_settings "$3"' _ "$AP" "$WTROOT/n-envt" "$T/envt.json")
  jq -c '[(.permissions.deny | map(select(startswith("Read(!")))), (.sandbox.filesystem.allowRead // [] | map(sub(".*/n-envt/"; "")))]' "$T/envt.json"; }
conf
v=$(rules_of); [ "$v" = '[["Read(!.env.example)","Read(!app/.env.sample)"],[".env.example","app/.env.sample"]]' ] && ok || bad "templates: $v"
conf "isolation.deny_read = **/.env*,**/.env.example"
v=$(rules_of); [ "$v" = '[["Read(!app/.env.sample)"],["app/.env.sample"]]' ] && ok || bad "spelled out: $v"

name="isolation: rebuilt on every step — an empty network list and no test_env_file"
conf "isolation.network ="
scenario iso2 'result success 0.3 "AUTOPILOT: DONE"'
step T-60 t-60-iso
expect_json '.sandbox.network.allowedDomains' '[]'
expect_json '.sandbox.filesystem' 'null'
jq -e '.permissions.deny | index("Read(!.env.test)")' "$S60" >/dev/null && bad "carve-out without test_env_file" || ok
jq -e '.permissions.deny | index("Read(~/.ssh/**)")' "$S60" >/dev/null && ok || bad "default deny_read missing"
conf

# ---------------------------------------------------------------- step outcomes and safety (H4)
DENIED='[{"tool_name":"Bash","tool_use_id":"x","tool_input":{"command":"curl https://example.invalid"}}]'
name="denials = warn: a step that advanced and ended DONE → advanced, the denied calls in its report and a WARN line"
conf "denials = warn"
scenario deniedwarn "mkchange \"\$C\" Approved 0 1; result success 0.2 'Proposal approved.
AUTOPILOT: DONE' '$DENIED'"
step T-70 t-70-warn --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "
expect_has "WARN  1 denied tool call(s) in an advanced step"
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "Denied tool calls (denials = warn):"; expect_has "- Bash: curl https://example.invalid"; expect_has "Proposal approved."
name="denials = warn: the same denial without an advanced state → needs-human, as with park"
scenario deniedwarn2 "result success 0.2 'AUTOPILOT: DONE' '$DENIED'"
step T-71 t-71-warn --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "allowed_tools"; expect_has "- Bash: curl https://example.invalid"
name="denials = warn: advanced but the last line is NEEDS HUMAN → needs-human"
scenario deniedwarn3 "mkchange \"\$C\" Approved 0 1; result success 0.2 '## NEEDS HUMAN
- which route?
AUTOPILOT: NEEDS HUMAN' '$DENIED'"
step T-72 t-72-warn --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "; expect_not "denied tool call(s) in an advanced step"
name="denials = park (the default): the same advanced DONE step → needs-human"
conf
scenario deniedpark "mkchange \"\$C\" Approved 0 1; result success 0.2 'AUTOPILOT: DONE' '$DENIED'"
step T-73 t-73-park --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_not "denials = warn"

name="denials = park: only plain reads denied in an advanced DONE step → advanced, the calls in its report (#13)"
READS='[{"tool_name":"Bash","tool_use_id":"x","tool_input":{"command":"cd src && cat a.ts b.ts"}},{"tool_name":"Read","tool_use_id":"y","tool_input":{"file_path":"/etc/hosts"}}]'
scenario deniedreads "mkchange \"\$C\" Approved 0 1; result success 0.2 'AUTOPILOT: DONE' '$READS'"
step T-73b t-73b-reads --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "; expect_has "WARN  2 denied tool call(s) in an advanced step"
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "Denied tool calls (plain reads only):"; expect_has "- Bash: cd src && cat a.ts b.ts"
name="denials = park: a denied read in a step that did not advance → needs-human"
scenario deniedreads2 "result success 0.2 'AUTOPILOT: DONE' '$READS'"
step T-73c t-73c-reads --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
name="denials = park: a denied test run among plain reads → needs-human, naming the call that decided"
MIXED='[{"tool_name":"Bash","tool_use_id":"x","tool_input":{"command":"cat a.ts"}},{"tool_name":"Bash","tool_use_id":"y","tool_input":{"command":"cd app && make test | tail -5"}}]'
scenario deniedmixed "mkchange \"\$C\" Approved 0 1; result success 0.2 'AUTOPILOT: DONE' '$MIXED'"
step T-73d t-73d-mixed --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "- Bash: cat a.ts"; expect_has "The others are plain reads; these decided:"
[ "$(tail -n 1 "$r")" = "- Bash: cd app && make test | tail -5" ] && ok || bad "the last line is not the deciding call: $(tail -n 1 "$r")"

# a question outranks the denied calls: the report opens with it, the calls follow (#12)
QTEXT='Some findings.

## NEEDS HUMAN
1. Which route? — recommended: A; alternative: B

AUTOPILOT: NEEDS HUMAN'
for mode in park warn; do
  name="denials = $mode: a session that ends with a NEEDS HUMAN section → its question first, the denied calls below"
  conf "denials = $mode"
  scenario "deniedq$mode" "mkchange \"\$C\" Approved 0 1; result success 0.2 '$QTEXT' '$DENIED'"
  step "T-175$mode" "t-175-$mode" --issue "$T/issue.md"
  expect_code 3; expect_has "OUTCOME needs-human propose "
  r=$(report_of); out=$(cat "$r" 2>/dev/null)
  [ "$(head -n 1 "$r" 2>/dev/null)" = "## NEEDS HUMAN" ] && ok || bad "the report does not open with the question"
  expect_has "1. Which route? — recommended: A"; expect_not "needed tools outside"
  [ "$(grep -c 'curl https://example.invalid' "$r" 2>/dev/null)" = 1 ] && ok || bad "the denied call is not listed once"
done
conf
name="calls denied, the last line NEEDS HUMAN without a section → the denied tools"
scenario deniednosec "mkchange \"\$C\" Approved 0 1; result success 0.2 'I could not run it.
AUTOPILOT: NEEDS HUMAN' '$DENIED'"
step T-176 t-176-nosec --issue "$T/issue.md"
expect_code 3; r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "needed tools outside"
name="calls denied, the last line FAILED → the denied tools"
scenario deniedfailed "result success 0.2 'Red tests.
AUTOPILOT: FAILED' '$DENIED'"
step T-177 t-177-failed --issue "$T/issue.md"
expect_code 3; r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "needed tools outside"

# files git ignores (info/exclude is shared by every worktree of the project)
printf '%s\n' .env.local .env.cache dist/ >> "$P/.git/info/exclude"
name="an ignored .env.local written through Bash → needs-human naming it (protected_paths), marked as ignored"
scenario ignenv 'mkchange "$C" Approved 0 1; echo SECRET=1 > .env.local
result success 0.2 "AUTOPILOT: DONE"'
step T-74 t-74-ign --issue "$T/issue.md"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has '- `.env.local` — protected_paths: .env* (ignored by git'
expect_has "Outcome before this check: advanced."
expect_file "$WTROOT/t-74-ign/.autopilot/scope-violation"
name="an ignored dist/x.js (not under protected_paths) → advanced"
scenario igndist 'mkchange "$C" Approved 0 1; mkdir -p dist; echo "x" > dist/x.js
result success 0.2 "AUTOPILOT: DONE"'
step T-75 t-75-dist --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "
name="a pre-existing ignored protected file the session leaves alone → no finding"
mk n-pre; in_wt n-pre 'mkchange n-pre Approved 0 2; mkdir -p config; echo A=1 > config/.env.cache'
APPLY1='sed -i.bak "s/^- \[ \] T-0$N/- [x] T-0$N/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; echo "// $N" >> src/a.ts; git commit -qam "feat: T-0$N"'
scenario prekeep "N=1; $APPLY1
result success 0.5 'AUTOPILOT: DONE'"
step T-76 n-pre
expect_code 0; expect_has "OUTCOME advanced apply "
name="… the same file with changed content → finding"
scenario prechange "N=2; $APPLY1; echo A=2 > config/.env.cache
result success 0.5 'AUTOPILOT: DONE'"
step T-76 n-pre
expect_code 3; expect_has "OUTCOME needs-human apply "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has '- `config/.env.cache` — protected_paths: .env*'
name="the runner's .env.test (test_env_file) → no finding, also when the session's tests touch it"
printf 'DATABASE_URL=postgres://test\n' > "$T/test.env"
conf "test_env_file = $T/test.env"
scenario envtest 'mkchange "$C" Approved 0 1; echo "CACHE=1" >> .env.test
result success 0.2 "AUTOPILOT: DONE"'
step T-77 t-77-envt --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "
conf

name="stopped by the kill switch with a dirty tree → needs-human (no attempt), the files and the set-aside sentence"
scenario stopdirty "mkchange \"\$C\" Approved 0 1; echo wip > \"ai/changes/\$C/wip.md\"; echo changed >> README.md; touch '$H/STOP'; sleep 30"
STEP_ENV="REGENT_AUTOPILOT_STOP_POLL=1"
step T-78 t-78-stop --issue "$T/issue.md"
STEP_ENV=""; rm -f "$H/STOP"
expect_code 3; expect_has "OUTCOME needs-human propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "stopped by kill switch — no attempt counted"; expect_has "ai/changes/t-78-stop/wip.md"; expect_has "README.md"
expect_has "Removing the label sets them aside on "; expect_has "(kept under .autopilot/set-aside-*) and goes on from the committed branch."
expect_eq() { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
expect_eq "$(awk -F '\t' '$1 == "propose" { print $2 }' "$WTROOT/t-78-stop/.autopilot/attempts" 2>/dev/null)" ""
name="stopped with a clean tree → stopped, exit 11"
scenario stopclean "touch '$H/STOP'; sleep 30"
STEP_ENV="REGENT_AUTOPILOT_STOP_POLL=1"
step T-79 t-79-stop --issue "$T/issue.md"
STEP_ENV=""; rm -f "$H/STOP"
expect_code 11; expect_has "OUTCOME stopped propose "
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_not "Removing the label"

name="a dirty worktree at the step start → set aside (patch, untracked copy, clean tree, ignored file kept); the session runs"
mkdir -p "$WTROOT/t-78-stop/dist"; echo keep > "$WTROOT/t-78-stop/dist/keep.js"
rm -f "$T/claude.calls"
scenario afteraside '[ -z "$(git status --porcelain)" ] && [ -f dist/keep.js ] && echo "export const b = 2;" >> src/a.ts \
  && sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak && git commit -qam "feat: T-01"
result success 0.5 "T-01 done.
AUTOPILOT: DONE"'
step T-78 t-78-stop
expect_code 0; expect_has "OUTCOME advanced apply "
expect_has "set aside 2 uncommitted file(s) on "
[ "$(calls)" = 1 ] && ok || bad "the session did not run after the set-aside"
SA=$(ls -d "$WTROOT/t-78-stop/.autopilot/"set-aside-* 2>/dev/null | head -n 1)
[ -n "$SA" ] && ok || bad "no set-aside directory"
grep -q '^+changed$' "$SA/tracked.patch" 2>/dev/null && ok || bad "tracked.patch lacks the README change"
[ "$(cat "$SA/untracked/ai/changes/t-78-stop/wip.md" 2>/dev/null)" = wip ] && ok || bad "the untracked file was not copied"
expect_nofile "$WTROOT/t-78-stop/ai/changes/t-78-stop/wip.md"
grep -q changed "$WTROOT/t-78-stop/README.md" && bad "README.md still changed" || ok
[ "$(cat "$WTROOT/t-78-stop/dist/keep.js" 2>/dev/null)" = keep ] && ok || bad "the ignored file was touched"
[ -z "$(git -C "$WTROOT/t-78-stop" status --porcelain)" ] && ok || bad "the tree is not clean"
r=$(report_of); out=$(cat "$r" 2>/dev/null); expect_has "set aside 2 uncommitted file(s) on "; expect_has "T-01 done."
name="a clean worktree at the step start → nothing set aside"
scenario noop2 'result success 0.1 "AUTOPILOT: DONE"'
step T-78 t-78-stop
expect_has "OUTCOME retry verify "; expect_not "set aside"
[ "$(ls -d "$WTROOT/t-78-stop/.autopilot/"set-aside-* 2>/dev/null | wc -l | tr -d ' ')" = 1 ] && ok || bad "another set-aside"

# ---------------------------------------------------------------- git credentials (H4)
name="git credentials: a session's git gets no password from the machine's helpers (plain or URL-scoped), no agent, no askpass"
cp "$T/home/.gitconfig" "$T/home/.gitconfig.keep"
printf '[credential]\n\thelper = "!f() { echo username=u; echo password=leaked-plain; }; f"\n[credential "https://git.example.com"]\n\thelper = "!f() { echo username=u; echo password=leaked-url; }; f"\n' >> "$T/home/.gitconfig"
printf 'protocol=https\nhost=git.example.com\n\n' | git credential fill 2>/dev/null | grep -q '^password=leaked' && ok || bad "the fixture's helpers do not answer outside a session"
# a git wrapper first on PATH: at the runner's first network call (fetch, ls-remote, push) it asks the credential
# helpers that call's environment has, and records its GIT_CONFIG_* variables
REALGIT=$(command -v git)
cat > "$T/bin/git" <<EOF
#!/bin/bash
case " \$* " in
  *" fetch "*|*" ls-remote "*|*" push "*)
    if [ ! -f "$T/runner-env.out" ]; then
      printf 'protocol=https\nhost=git.example.com\n\n' | env -u GIT_ASKPASS "$REALGIT" credential fill > "$T/runner-cred.out" 2>&1
      printf 'protocol=https\nhost=other.example.com\n\n' | env -u GIT_ASKPASS GIT_TERMINAL_PROMPT=0 "$REALGIT" credential fill > "$T/runner-other.out" 2>&1
      env | grep '^GIT_CONFIG' > "$T/runner-env.out"
    fi ;;
esac
exec "$REALGIT" "\$@"
EOF
chmod +x "$T/bin/git"
conf "git.push_url = https://git.example.com/acme/app.git"
scenario credprobe "printf 'protocol=https\nhost=git.example.com\n\n' | git credential fill > '$T/session-cred.out' 2>&1
echo \"token=\${REGENT_GIT_TOKEN:-unset} user=\${REGENT_GIT_USER:-unset} ssh=\${SSH_AUTH_SOCK:-unset} askpass=\${GIT_ASKPASS:-unset}\" >> '$T/session-cred.out'
env | grep '^GIT_CONFIG' >> '$T/session-cred.out'
mkchange \"\$C\" Approved 0 1; result success 0.2 'AUTOPILOT: DONE'"
rm -f "$T/claude.calls"
STEP_ENV="REGENT_GIT_TOKEN=tok-GIT-SECRET SSH_AUTH_SOCK=$T/agent.sock GIT_ASKPASS=/bin/echo"
step T-80 t-80-cred --issue "$T/issue.md"
STEP_ENV=""
expect_code 0; expect_has "OUTCOME advanced propose "
expect_not "tok-GIT-SECRET"
out=$(cat "$T/session-cred.out" 2>/dev/null)
expect_not "password="
expect_has "token=unset user=unset ssh=unset askpass=unset"
expect_has "GIT_CONFIG_COUNT=1"; expect_has "GIT_CONFIG_KEY_0=credential.helper"; expect_not "GIT_CONFIG_VALUE_1"
name="git credentials: the runner's helper answers with REGENT_GIT_TOKEN for the push host only; the token is in no GIT_CONFIG_* value"
out=$(cat "$T/runner-cred.out" 2>/dev/null)
expect_has "username=oauth2"; expect_has "password=tok-GIT-SECRET"
out=$(cat "$T/runner-other.out" 2>/dev/null); expect_not "password="
out=$(cat "$T/runner-env.out" 2>/dev/null)
expect_has "GIT_CONFIG_COUNT=2"; expect_has "GIT_CONFIG_VALUE_1=!f()"; expect_not "tok-GIT-SECRET"
grep -qF tok-GIT-SECRET "$T/claude.calls" && bad "the token reached claude's arguments" || ok
name="project code the runner starts (setup_cmd, hooks of worktree add, merge, commit) sees none of the runner's secrets"
for h in post-checkout pre-merge-commit prepare-commit-msg post-merge; do
  printf '#!/bin/bash\n[ -n "${REGENT_AUTOPILOT:-}" ] || env > "%s/hook-%s.env"\nexit 0\n' "$T" "$h" > "$P/.git/hooks/$h"
  chmod +x "$P/.git/hooks/$h"
done
conf "git.push_url = https://git.example.com/acme/app.git" "setup_cmd = env > $T/hook-setup.env"
SECRETS="REGENT_GIT_TOKEN=tok-GIT-SECRET REGENT_GIT_USER=bot-user REGENT_REPORT_WEBHOOK=https://hook.invalid/x CLAUDE_CODE_OAUTH_TOKEN=oauth-SECRET"
scenario hookprop 'mkchange "$C" Approved 0 1; result success 0.2 "AUTOPILOT: DONE"'
STEP_ENV=$SECRETS
step T-82 t-82-hooks --issue "$T/issue.md"
expect_code 0; expect_has "OUTCOME advanced propose "
echo more >> "$P/README.md"; git -C "$P" -c core.hooksPath=/dev/null commit -qam "base moves"; git -C "$P" push -q origin master 2>/dev/null
rm -f "$T/runner-env.out" "$T/runner-cred.out"
scenario hookapply 'sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; git commit -qam "feat: T-01"
result success 0.5 "AUTOPILOT: DONE"'
step T-82 t-82-hooks
STEP_ENV=""
expect_code 0; expect_has "OUTCOME advanced apply "; expect_has "INFO merged origin/master into regent/t-82-hooks"
for h in setup post-checkout pre-merge-commit prepare-commit-msg post-merge; do
  f="$T/hook-$h.env"
  [ -s "$f" ] && ok || bad "the $h hook did not run"
  for v in tok-GIT-SECRET bot-user secret-tracker secret-trello sk-secret-api oauth-SECRET hook.invalid; do
    grep -qF -- "$v" "$f" 2>/dev/null && bad "$h sees $v" || ok
  done
  grep -qE '^GIT_CONFIG_(COUNT|KEY_|VALUE_)' "$f" 2>/dev/null && bad "$h sees the runner's credential helper" || ok
done
name="… while the runner's fetch still authenticates through its helper"
out=$(cat "$T/runner-cred.out" 2>/dev/null); expect_has "username=bot-user"; expect_has "password=tok-GIT-SECRET"
out=$(cat "$T/runner-env.out" 2>/dev/null); expect_has "GIT_CONFIG_COUNT=2"; expect_not "tok-GIT-SECRET"
rm -f "$P/.git/hooks/post-checkout" "$P/.git/hooks/pre-merge-commit" "$P/.git/hooks/prepare-commit-msg" "$P/.git/hooks/post-merge"

name="git credentials: Trello without REGENT_GIT_USER → exit 2 before any step"
conf "tracker = trello" "git.push_url = https://git.example.com/acme/app.git"
STEP_ENV="REGENT_GIT_TOKEN=tok-GIT-SECRET"
step T-81 t-81-cred --dry-run
STEP_ENV=""
expect_code 2; expect_has "ERROR REGENT_GIT_TOKEN is set but REGENT_GIT_USER is not"
mv "$T/home/.gitconfig.keep" "$T/home/.gitconfig"
rm -f "$T/bin/git"
conf

# ---------------------------------------------------------------- archive = in-mr (docs/autopilot.md#archive)
# the in-MR archive scenarios: the fake session merges the delta into ai/specs/demo.md and moves the change, as
# /regent:archive does — one commit (the skill's Step 3.8) or two
ARCH_SPEC='printf "# Spec: demo\n\n### REQ-001: Demo\n\n**Acceptance Criteria:**\n- [ ] AC-1: it works\n\n## History\n\n| Date | Change | Type | Description |\n|------|--------|------|-------------|\n| 2026-11-16 | $C | feature | A ping endpoint. |\n" > ai/specs/demo.md'
ARCH_MOVE='mkdir -p ai/changes/archive; git mv ai/changes/$C ai/changes/archive/2026-11-16-$C'
ARCH_RESULT='result success 1.1 "## Archive: $C

## Retrospective
NO FINDINGS

AUTOPILOT: DONE"'
# arch_wt <change>: a worktree with the change done and a PASS, at the branch's start
arch_wt() { mk "$1"; in_wt "$1" "mkchange $1 Approved 2 2; verification $1 PASS"; }
head_of() { git -C "$WTROOT/$1" rev-parse HEAD; }

name="in-mr: a PASS without drift → next archive; archive = off keeps deliver"
arch_wt n-ar1
conf "archive = in-mr"
[ "$(nx n-ar1)" = archive ] && ok || bad "in-mr, PASS and no drift → archive"
step T-60 n-ar1 --dry-run
expect_has "next: archive (Verdict PASS, no drift — archive in the MR (archive = in-mr))"
conf "archive = mr"
[ "$(nx n-ar1)" = deliver ] && ok || bad "archive = mr → deliver"
conf
[ "$(nx n-ar1)" = deliver ] && ok || bad "archive = off → deliver"

name="in-mr: a PASS with drift still verifies first; open tasks still apply"
arch_wt n-ar2
in_wt n-ar2 'echo "export const a = 2;" > src/a.ts; git commit -qam drift'
conf "archive = in-mr"
[ "$(nx n-ar2)" = verify ] && ok || bad "drift → verify"
mk n-ar3; in_wt n-ar3 'mkchange n-ar3 Approved 1 2'
[ "$(nx n-ar3)" = apply ] && ok || bad "open tasks → apply"
conf

name="in-mr: the dry-run names the archive session — the in-the-MR prompt, the route, the command"
arch_wt n-ar4
conf "archive = in-mr" "model = opus" "effort.apply = low"
step T-61 n-ar4 --dry-run
expect_has "route: model opus (model) · effort default (-)"
expect_has "-p '/regent:archive n-ar4 — unattended, in the MR: the change branch, before the merge'"
expect_has "REGENT_AUTOPILOT_STEP=archive"
conf

name="an archived branch: committed → deliver in any mode, uncommitted → archive"
mk n-ar5; in_wt n-ar5 'mkchange n-ar5 Approved 2 2; verification n-ar5 PASS; mkdir -p ai/changes/archive; git mv ai/changes/n-ar5 ai/changes/archive/2026-11-16-n-ar5'
[ "$(nx n-ar5)" = archive ] && ok || bad "moved, not committed → archive (off)"
step T-62 n-ar5 --dry-run
expect_has "next: archive (incomplete archive"
conf "archive = in-mr"
[ "$(nx n-ar5)" = archive ] && ok || bad "moved, not committed → archive (in-mr)"
in_wt n-ar5 'git commit -qm "chore: archive n-ar5"'
[ "$(nx n-ar5)" = deliver ] && ok || bad "committed → deliver (in-mr)"
step T-62 n-ar5 --dry-run
expect_has "next: deliver (archived in the MR (ai/changes/archive/2026-11-16-n-ar5))"
conf
[ "$(nx n-ar5)" = deliver ] && ok || bad "committed → deliver (off)"
conf "archive = mr"
[ "$(nx n-ar5)" = deliver ] && ok || bad "committed → deliver (mr)"
conf
name="… the runner step deliver on an archived branch: its report names the archive, no session"
rm -f "$T/claude.calls"
step T-62 n-ar5
expect_code 0; expect_has "OUTCOME deliver deliver "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "archived in the MR (ai/changes/archive/2026-11-16-n-ar5)"
[ "$(calls)" = 0 ] && ok || bad "a runner step started claude"

name="in-mr archive, two commits: one chore: archive commit with the trailer, OUTCOME deliver archive, the in-the-MR prompt"
arch_wt n-ar6
conf "archive = in-mr"
scenario arch2 "mkdir -p ai/specs
$ARCH_SPEC
git add -f ai/specs/demo.md; git commit -q -m \"docs: merge the specs of \$C\"
$ARCH_MOVE
git commit -q -m \"chore: archive \$C\"
$ARCH_RESULT"
rm -f "$T/claude.calls"
start=$(head_of n-ar6)
step T-63 n-ar6
expect_code 0
expect_has "OUTCOME deliver archive "
expect_eq "$(git -C "$WTROOT/n-ar6" rev-list --count "$start..HEAD")" 1
expect_eq "$(git -C "$WTROOT/n-ar6" log -1 --format=%s)" "chore: archive n-ar6"
git -C "$WTROOT/n-ar6" log -1 --format=%B | grep -qx 'Regent-Archive: n-ar6' && ok || bad "no Regent-Archive trailer: $(git -C "$WTROOT/n-ar6" log -1 --format=%B)"
git -C "$WTROOT/n-ar6" log -1 --format=%B | grep -qiE 'co-authored|generated' && bad "AI attribution in the commit" || ok
expect_eq "$(git -C "$WTROOT/n-ar6" rev-parse HEAD^)" "$start"
[ -e "$WTROOT/n-ar6/ai/changes/n-ar6" ] && bad "ai/changes/n-ar6 still there" || ok
[ -f "$WTROOT/n-ar6/ai/changes/archive/2026-11-16-n-ar6/proposal.md" ] && ok || bad "no archived directory"
git -C "$WTROOT/n-ar6" show --stat --format= HEAD | grep -q 'ai/specs/demo.md' && ok || bad "the merged spec is not in the one commit"
[ -z "$(git -C "$WTROOT/n-ar6" status --porcelain)" ] && ok || bad "the worktree is not clean"
grep -qF -- '-p /regent:archive n-ar6 — unattended, in the MR: the change branch, before the merge' "$T/claude.calls" && ok || { out=$(cat "$T/claude.calls"); bad "the archive prompt"; }
grep -q '^PROFILE step=archive change=n-ar6 ' "$T/claude.calls" && ok || bad "the archive write profile not exported"
expect_eq "$(cat "$WTROOT/n-ar6/.autopilot/retro")" "NO FINDINGS"
awk -F '\t' '$3 == "T-63" && $4 == "archive" && $5 == "1.100000"' "$LEDGER" | grep -q . && ok || { out=$(cat "$LEDGER"); bad "the ledger line is not the issue key's, step archive"; }
step T-63 n-ar6 --dry-run
expect_has "next: deliver (archived in the MR"

name="in-mr archive, one commit already (the skill's own): sealed again with the trailer, still one commit"
arch_wt n-ar7
scenario arch1 "mkdir -p ai/specs
$ARCH_SPEC
$ARCH_MOVE
git add -f ai/specs/demo.md
git commit -q -m \"chore: archive \$C\" -- ai/specs/demo.md ai/changes/\$C ai/changes/archive/2026-11-16-\$C
$ARCH_RESULT"
start=$(head_of n-ar7)
step T-64 n-ar7
expect_has "OUTCOME deliver archive "
expect_eq "$(git -C "$WTROOT/n-ar7" rev-list --count "$start..HEAD")" 1
git -C "$WTROOT/n-ar7" log -1 --format=%B | grep -qx 'Regent-Archive: n-ar7' && ok || bad "no trailer"

name="in-mr archive: NEEDS HUMAN after commits → the branch is back at the start, needs-human archive, the report says rolled back"
arch_wt n-ar8
scenario archnh "mkdir -p ai/specs
$ARCH_SPEC
git add -f ai/specs/demo.md; git commit -q -m \"docs: merge the specs of \$C\"
result success 0.4 \"## NEEDS HUMAN
1. Which spec file takes the REQ? — recommended: demo

AUTOPILOT: NEEDS HUMAN\""
start=$(head_of n-ar8)
step T-65 n-ar8
expect_code 3
expect_has "OUTCOME needs-human archive "
expect_eq "$(head_of n-ar8)" "$start"
[ -f "$WTROOT/n-ar8/ai/changes/n-ar8/proposal.md" ] && ok || bad "the change is not back under ai/changes/"
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "rolled back 1 archive commit(s), tip was "
expect_has "Which spec file takes the REQ?"

name="in-mr archive: a write to src/ in the session → scope needs-human, rolled back, the rolled-back branch may be pushed"
arch_wt n-ar9
scenario archscope "mkdir -p ai/specs
$ARCH_SPEC
echo '// sneaked' >> src/a.ts
git add -f ai/specs/demo.md src/a.ts; git commit -q -m \"docs: merge the specs of \$C\"
$ARCH_MOVE
git commit -q -m \"chore: archive \$C\"
$ARCH_RESULT"
start=$(head_of n-ar9)
step T-66 n-ar9
expect_code 3
expect_has "OUTCOME needs-human archive "
expect_eq "$(head_of n-ar9)" "$start"
grep -q sneaked "$WTROOT/n-ar9/src/a.ts" && bad "src/a.ts keeps the session's write" || ok
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has '`src/a.ts` — archive writes ai/specs/ and ai/changes/ only'
expect_has "rolled back 2 archive commit(s)"
expect_nofile "$WTROOT/n-ar9/.autopilot/scope-violation"

name="in-mr archive that did not advance (the change still under ai/changes/): retry, rolled back"
arch_wt n-ar10
scenario archretry "mkdir -p ai/specs
$ARCH_SPEC
git add -f ai/specs/demo.md; git commit -q -m \"docs: merge the specs of \$C\"
$ARCH_RESULT"
start=$(head_of n-ar10)
step T-67 n-ar10
expect_code 3
expect_has "OUTCOME retry archive "
expect_eq "$(head_of n-ar10)" "$start"
expect_eq "$(awk -F '\t' '$1 == "archive" { print $2 }' "$WTROOT/n-ar10/.autopilot/attempts")" 1

name="in-mr archive that leaves the move uncommitted: failed, the files set aside, the branch at the start"
arch_wt n-ar11
scenario archdirty "mkdir -p ai/specs
$ARCH_SPEC
$ARCH_MOVE
$ARCH_RESULT"
start=$(head_of n-ar11)
step T-68 n-ar11
expect_code 3
expect_has "OUTCOME failed archive "
expect_eq "$(head_of n-ar11)" "$start"
[ -z "$(git -C "$WTROOT/n-ar11" status --porcelain)" ] && ok || bad "the worktree is not clean after the rollback"
ls -d "$WTROOT/n-ar11/.autopilot/set-aside-"* >/dev/null 2>&1 && ok || bad "nothing set aside"

name="in-mr archive: a merge commit among the session's commits → needs-human, nothing sealed, rolled back"
arch_wt n-ar12
scenario archmerge "mkdir -p ai/specs
$ARCH_SPEC
git switch -q -c side; echo side > ai/specs/side.md; git add -f ai/specs/side.md; git commit -q -m side; git switch -q -
git add -f ai/specs/demo.md; git commit -q -m \"docs: merge the specs of \$C\"
git merge -q --no-ff side -m \"merge side\"
$ARCH_MOVE
git commit -q -m \"chore: archive \$C\"
$ARCH_RESULT"
start=$(head_of n-ar12)
step T-69 n-ar12
expect_code 3
expect_has "OUTCOME needs-human archive "
expect_eq "$(head_of n-ar12)" "$start"
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "merge commit"

name="in-mr archive with scope = warn: the findings of rule_scope are kept for the MR (sdd-check diff cannot see the moved change)"
arch_wt n-ar13
in_wt n-ar13 'mkdir -p docs; echo extra > docs/extra.md; git add -f docs/extra.md; git commit -qm "docs: extra"; verification n-ar13 PASS'
conf "archive = in-mr" "scope = warn"
scenario archwarn "mkdir -p ai/specs
$ARCH_SPEC
$ARCH_MOVE
git add -f ai/specs/demo.md
git commit -q -m \"chore: archive \$C\" -- ai/specs/demo.md ai/changes/\$C ai/changes/archive/2026-11-16-\$C
$ARCH_RESULT"
step T-70 n-ar13
expect_has "OUTCOME deliver archive "
grep -qF '`docs/extra.md`' "$WTROOT/n-ar13/.autopilot/scope-warn" 2>/dev/null && ok || bad "scope-warn: $(cat "$WTROOT/n-ar13/.autopilot/scope-warn" 2>/dev/null)"
conf

name="in-mr archive: a scope violation and a rollback that fails (a stale index.lock) → the marker stays, nothing is pushed, the report says it"
arch_wt n-ar14
conf "archive = in-mr"
scenario archlock "mkdir -p ai/specs
$ARCH_SPEC
echo '// sneaked' >> src/a.ts
git add -f ai/specs/demo.md src/a.ts; git commit -q -m \"docs: merge the specs of \$C\"
$ARCH_MOVE
git commit -q -m \"chore: archive \$C\"
: > \"\$(git rev-parse --git-path index.lock)\"
$ARCH_RESULT"
start=$(head_of n-ar14)
step T-71 n-ar14
expect_code 3
expect_has "OUTCOME needs-human archive "
[ -s "$WTROOT/n-ar14/.autopilot/scope-violation" ] && ok || bad "the scope marker is gone: the rejected commits would be pushed"
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "could not be rolled back"
expect_not "rolled back 2 archive commit(s)"
rm -f "$(git -C "$WTROOT/n-ar14" rev-parse --git-path index.lock)"
conf

name="in-mr archive: the report of a rollback never says the label sets the files aside, and never both rolled-back wordings"
arch_wt n-ar15
conf "archive = in-mr"
scenario archscope2 "mkdir -p ai/specs
$ARCH_SPEC
echo '// sneaked' >> src/a.ts
git add -f ai/specs/demo.md src/a.ts; git commit -q -m \"docs: merge the specs of \$C\"
echo dirty > src/dirty.ts
$ARCH_MOVE
git commit -q -m \"chore: archive \$C\" -- ai/changes
$ARCH_RESULT"
step T-72 n-ar15
conf
expect_has "OUTCOME needs-human archive "
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "rolled back"
expect_not "Removing the label sets them aside"
expect_not "The archive is rolled back"
expect_not "a person decides what to keep"
expect_not "stay on branch"

name="in-mr archive: a refused seal commit — git's own words are in the reason, the branch is rolled back"
arch_wt n-ar16
conf "archive = in-mr"
mkdir -p "$P/.git/hooks"
printf '#!/bin/sh\ngrep -q "^Regent-Archive:" "$1" && { echo "HOOK-SAYS: archive subject refused" >&2; exit 1; }\nexit 0\n' > "$P/.git/hooks/commit-msg"; chmod +x "$P/.git/hooks/commit-msg"
scenario archhook "mkdir -p ai/specs
$ARCH_SPEC
git add -f ai/specs/demo.md; git commit -q -m \"docs: merge the specs of \$C\"
$ARCH_MOVE
git commit -q -m \"docs: move \$C\"
$ARCH_RESULT"
start=$(head_of n-ar16)
step T-73 n-ar16
rm -f "$P/.git/hooks/commit-msg"
conf
expect_has "OUTCOME needs-human archive "
expect_eq "$(head_of n-ar16)" "$start"
r=$(report_of); out=$(cat "$r" 2>/dev/null)
expect_has "git commit of the archive failed"
expect_has "HOOK-SAYS: archive subject refused"

name="a branch from a base that already holds the archive (a reopened issue) is not archived: no commit of its own carries it"
mk n-ar17
in_wt n-ar17 'mkchange n-ar18 Approved 2 2; verification n-ar18 PASS; mkdir -p ai/changes/archive; git mv ai/changes/n-ar18 ai/changes/archive/2026-11-16-n-ar18; git commit -qm "chore: archive n-ar18" -m "Regent-Archive: n-ar18"; git push -q origin HEAD:refs/heads/trunk'
conf "archive = in-mr" "base_branch = trunk"
git -C "$WTROOT/n-ar17" fetch -q origin
git -C "$P" worktree add -q -b regent/n-ar18 "$WTROOT/n-ar18" origin/trunk 2>/dev/null; mkdir -p "$WTROOT/n-ar18/.autopilot"
[ "$(nx n-ar18)" = propose ] && ok || bad "a fresh branch from a base with the archive: $(nx n-ar18), not propose"
step T-74 n-ar18 --dry-run
expect_not "archived in the MR"
conf

# ---------------------------------------------------------------- model routing (E15)
# today_argv <change> <prompt>: the session's command line as it was before E15 — no --model, no --effort
today_argv() {
  printf '%s\0' -p "$2" --output-format stream-json --verbose --permission-mode dontAsk \
    --allowedTools "Read,Write,Edit,Grep,Glob,Task,Bash(make:*),Bash(git:*),Bash(npm:*),Bash(ls:*),Bash(cat:*),Bash(wc:*),Bash(head:*),Bash(tail:*),Bash(grep:*),Bash(sort:*),Bash(diff:*),Bash(mkdir:*),Bash(regent-sdd-check:*),Bash(bash $ROOT/scripts/sdd-check.sh:*)" \
    --permission-prompts none --max-budget-usd 3.00 --settings "$WTROOT/$1/.autopilot/settings.json"
}
argv_line() { tr '\0' ' ' < "$T/claude.argv" 2>/dev/null; }
argv_same() { # <change> <prompt>: the last session's argv equals today_argv, word for word
  today_argv "$1" "$2" > "$T/argv.want"
  if cmp -s "$T/argv.want" "$T/claude.argv"; then ok
  else out="want: $(tr '\0' ' ' < "$T/argv.want")
got:  $(argv_line)"; bad "the argv differs from the one before E15"; fi
}
# route_of <step> <size>: route_for in the project — model|its key|effort|its key
route_of() {
  out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" -c '. "$1"; config_load >/dev/null || exit 9; route_for "$2" "$3"
    printf "%s|%s|%s|%s\n" "$ROUTE_MODEL" "$ROUTE_MODEL_SRC" "$ROUTE_EFFORT" "$ROUTE_EFFORT_SRC"' _ "$AP" "$1" "$2" 2>&1)
}
PROUTE=' — unattended; the request is in .autopilot/issue.md'
scenario routeprop 'mkchange "$C" Approved 0 2; result success 0.5 "AUTOPILOT: DONE"'

name="routing: every route key empty (the default) → the session's argv is exactly the one before E15"
conf
rm -f "$T/claude.argv"
step T-150 t-150-route --issue "$T/issue.md"
expect_code 0
argv_same t-150-route "/regent:propose t-150-route$PROUTE"
expect_has 'INFO session: /regent:propose t-150-route — unattended; the request is in .autopilot/issue.md (max $3.00, model default by -, effort default by -)'
name="routing: the 16 keys written out empty → the same argv"
conf "model.S =" "model.M =" "model.L =" "model.propose =" "model.apply =" "model.verify =" "model.rework =" "model.archive =" \
  "effort.S =" "effort.M =" "effort.L =" "effort.propose =" "effort.apply =" "effort.verify =" "effort.rework =" "effort.archive ="
rm -f "$T/claude.argv"
step T-151 t-151-route --issue "$T/issue.md"
expect_code 0
argv_same t-151-route "/regent:propose t-151-route$PROUTE"
step T-151 t-151-route --dry-run
expect_has "route: model default (-) · effort default (-)"
expect_not "--model"
expect_not "--effort"

name="routing: model.S = sonnet on an S apply → --model sonnet, no --effort"
conf "model.S = sonnet"
mk n-route-s; in_wt n-route-s 'mkchange n-route-s Approved 0 2'
scenario routeapply 'sed -i.bak "s/^- \[ \] T-01/- [x] T-01/" ai/changes/$C/tasks.md && rm -f ai/changes/$C/tasks.md.bak; git commit -qam "feat: T-01"; result success 0.5 "AUTOPILOT: DONE"'
step T-152 n-route-s
expect_code 0; expect_has "OUTCOME advanced apply "
case " $(argv_line)" in *" --settings $WTROOT/n-route-s/.autopilot/settings.json --model sonnet ") ok ;; *) out=$(argv_line); bad "no --model sonnet at the end" ;; esac
case " $(argv_line)" in *" --effort "*) out=$(argv_line); bad "an --effort without a key" ;; *) ok ;; esac
expect_has "(max \$3.00, model sonnet by model.S, effort default by -)"
name="routing: the dry-run prints the route before the command line"
step T-152 n-route-s --dry-run
expect_has "route: model sonnet (model.S) · effort default (-)"
printf '%s\n' "$out" | awk '/^route: / { r = NR } /^command: / { c = NR } END { exit !(r && c && r == c - 1) }' && ok || bad "the route line is not right before command:"
expect_has "--model sonnet"
name="routing: --size overrides the Size of tasks.md; a bad --size is a usage error"
conf "model.S = sonnet" "model.L = opus"
step T-152 n-route-s --dry-run --size L
expect_has "route: model opus (model.L) · effort default (-)"
step T-152 n-route-s --dry-run --size XL
expect_code 2; expect_has "ERROR --size XL: S | M | L"

name="routing: model.verify = opus beats model.S on an S verify"
conf "model.S = sonnet" "model.verify = opus"
mk n-route-v; in_wt n-route-v 'mkchange n-route-v Approved 2 2'
scenario routeverify 'verification "$C" PASS; result success 0.8 "Verdict PASS.
AUTOPILOT: DONE"'
step T-153 n-route-v
expect_code 0; expect_has "OUTCOME advanced verify "
case " $(argv_line) " in *" --model opus "*) ok ;; *) out=$(argv_line); bad "no --model opus" ;; esac
expect_has "model opus by model.verify, effort default by -"

name="routing: effort.M = low with model = haiku → --model haiku --effort low (a propose: no tasks.md, size M)"
conf "model = haiku" "effort.M = low"
scenario routeprop 'mkchange "$C" Approved 0 2; result success 0.5 "AUTOPILOT: DONE"'
step T-154 t-154-route --issue "$T/issue.md"
expect_code 0
case " $(argv_line)" in *" --settings $WTROOT/t-154-route/.autopilot/settings.json --model haiku --effort low ") ok ;; *) out=$(argv_line); bad "not --model haiku --effort low" ;; esac
expect_has "model haiku by model, effort low by effort.M"

name="routing: route_for — the step key, then the size key, then model / effort; sync takes apply's; archive its own key, never a size key; the chore only model / effort"
conf "model = opus" "model.S = haiku" "model.apply = sonnet" "effort.apply = low" "effort.S = high"
route_of sync S;              expect_has "sonnet|model.apply|low|effort.apply"
route_of apply S;             expect_has "sonnet|model.apply|low|effort.apply"
route_of verify S;            expect_has "haiku|model.S|high|effort.S"
route_of verify M;            expect_has "opus|model||-"
route_of archive S;           expect_has "opus|model||-"
route_of dependency-update S; expect_has "opus|model||-"
conf "model = opus" "model.S = haiku" "model.archive = sonnet" "effort.archive = low" "effort.S = high"
route_of archive S;           expect_has "sonnet|model.archive|low|effort.archive"
route_of apply S;             expect_has "haiku|model.S|high|effort.S"
route_of dependency-update S; expect_has "opus|model||-"
conf
route_of propose S;           expect_has "|-||-"
conf

echo "autopilot-step.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
