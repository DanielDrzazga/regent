#!/usr/bin/env bash
# Tests for the autopilot triage (scripts/autopilot/select.sh, step.sh triage_run) through `autopilot.sh tick`: the
# two modes' ordering, a triaged issue not triaged again, the ready and not-ready outcomes with their labels and
# comments, an invalid result twice → failed without labels, the read-only command line, leftover mode below
# triage.budget_usd, shadow mode. A stateful fake `curl` first on PATH serves a GitHub tracker from a JSON state file;
# a fake `claude` answers a triage session (`--json-schema` on its command line) by $T/triage.mode and fails every
# other session; a local bare repo is origin. No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-triage.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-triage-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-triage.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"

# ------------------------------------------------------------------ fake tracker (curl)
# State $FAKE_STATE: {clock, issues: [{key, title, body, author, labels, created, state}], comments: [{key, author,
# created, body}]}. Log $FAKE_LOG: `CALL <method> <url>`.
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
method=GET out=/dev/stdout w="" data=""
while [ $# -gt 0 ]; do
  case "$1" in -X) method=$2; shift ;; -o) out=$2; shift ;; -w) w=$2; shift ;; --data-binary) data=${2#@}; shift ;; esac
  shift
done
url=""
while IFS= read -r line; do case "$line" in url*) url=${line#*= \"}; url=${url%\"} ;; esac; done
S=$FAKE_STATE
echo "CALL $method $url" >> "$FAKE_LOG"
[ -n "$data" ] || data=/dev/null
path=${url%%\?*}; query=""; case "$url" in *\?*) query=${url#*\?} ;; esac
page=$(printf '&%s&' "$query" | sed -n 's/.*&page=\([^&]*\)&.*/\1/p'); [ -n "$page" ] || page=1
upd() { jq "$@" "$S" > "$S.tmp" && mv "$S.tmp" "$S"; }
tick_clock() { upd '.clock += 1'; jq -r '1794830400 + .clock | todate' "$S"; }
status=200; body=""
GH='https://api\.github\.com/repos/acme/app'
if [ "$method" = GET ] && [[ $path =~ ^$GH/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | select(.state == "open") | {number: (.key | tonumber), state, title, body, user: {login: .author},
              created_at: .created, labels: [.labels[] | {name: .}]}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues/([0-9]+)$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '.issues[] | select(.key == $k) | {number: (.key | tonumber), title, body}' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues/([0-9]+)/comments$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {user: {login: .author}, created_at: .created, body}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GH/labels/ ]]; then body='{"name":"x"}'
elif [ "$method" = POST ] && [[ $path =~ ^$GH/labels$ ]]; then status=201; body='{}'
elif [ "$method" = POST ] && [[ $path =~ ^$GH/issues/([0-9]+)/labels$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --slurpfile d "$data" '(.issues[] | select(.key == $k) | .labels) |= (. + $d[0].labels | unique)'
  body='[]'
elif [ "$method" = DELETE ] && [[ $path =~ ^$GH/issues/([0-9]+)/labels/(.+)$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --arg l "${BASH_REMATCH[2]//%3A/:}" '(.issues[] | select(.key == $k) | .labels) |= map(select(. != $l))'
  body='[]'
elif [ "$method" = POST ] && [[ $path =~ ^$GH/issues/([0-9]+)/comments$ ]]; then
  k=${BASH_REMATCH[1]}; t=$(tick_clock)
  upd --arg k "$k" --arg t "$t" --slurpfile d "$data" '.comments += [{key: $k, author: "bot", created: $t, body: $d[0].body}]'
  status=201; body=$(jq -n --arg t "$t" '{created_at: $t}')
elif [ "$method" = GET ] && [[ $path =~ ^$GH/pulls$ ]]; then body='[]'
else
  status=404; body='{"message":"Not Found"}'; echo "UNMATCHED $method $url" >> "$FAKE_LOG"
fi
printf '%s' "$body" > "$out"
[ -n "$w" ] && printf '%s' "$status"
[ "$status" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"

# ------------------------------------------------------------------ fake claude
# A triage session (its command line has --json-schema) answers by $T/triage.mode: ready | notready | invalid (a result
# without structured output) | invalid-once (invalid, then ready). Each argument is logged on its own `ARG` line.
# Every other session fails (AUTOPILOT: FAILED) — only the triage is tested here.
cat > "$T/bin/claude" <<EOF
#!/bin/bash
echo "CALL" >> "$T/claude.calls"
for a in "\$@"; do printf 'ARG %s\n' "\$a" | head -n 1 >> "$T/claude.calls"; done
echo "PWD \$PWD" >> "$T/claude.calls"
echo '{"type":"system","subtype":"init"}'
case " \$* " in
  *" --json-schema "*)
    mode=\$(cat "$T/triage.mode" 2>/dev/null)
    if [ "\$mode" = invalid-once ]; then
      if [ -f "$T/triage.once" ]; then mode=ready; else : > "$T/triage.once"; mode=invalid; fi
    fi
    case "\$mode" in
      ready) so='{"ready":true,"size":"S","type":"bugfix","areas":["src/a.ts"],"questions":[],"summary":"Fix the ping answer."}' ;;
      notready) so='{"ready":false,"size":"M","type":"feature","areas":["src/","ai/docs/"],"questions":["Who may call the endpoint?","Which limit per minute?"],"summary":"Add a rate-limited ping."}' ;;
      *) so='' ;;
    esac
    if [ -n "\$so" ]; then
      jq -cn --argjson so "\$so" '{type: "result", subtype: "success", is_error: false, total_cost_usd: 0.05,
        session_id: "tri", result: "", structured_output: \$so, errors: [], permission_denials: []}'
    else
      jq -cn '{type: "result", subtype: "success", is_error: false, total_cost_usd: 0.05, session_id: "tri",
        result: "I think it is small.", errors: [], permission_denials: []}'
    fi ;;
  *)
    jq -cn '{type: "result", subtype: "success", is_error: false, total_cost_usd: 0.1, session_id: "s",
      result: "no\nAUTOPILOT: FAILED", errors: [], permission_denials: []}' ;;
esac
EOF
chmod +x "$T/bin/claude"

# lib.sh: mkchange <change> <Status> — a change with two open tasks, committed
cat > "$T/lib.sh" <<'EOF'
mkchange() {
  local c=$1 dir="ai/changes/$1"
  mkdir -p "$dir/specs"
  printf '# Proposal: %s\n\n## Metadata\n\n| Field | Value |\n|-------|-------|\n| Type | feature |\n| Status | %s |\n\n## Decisions and assumptions\n\n| Date | Type | Issue | Resolution |\n|------|------|-------|------------|\n' "$c" "$2" > "$dir/proposal.md"
  printf '# Design: %s\n\n### Affected Files\n\n| Layer | Changes | Files |\n|-------|---------|-------|\n| Domain | demo | `src/a.ts` |\n' "$c" > "$dir/design.md"
  printf '# Spec: demo — Delta for %s\n\n## ADDED\n\n### REQ-001: Demo\n\n**Acceptance Criteria:**\n- [ ] AC-1: it works\n' "$c" > "$dir/specs/demo.md"
  printf '# Tasks: %s\n\n## Implementation\n- [ ] T-01: [BE] step 1 — REQ-001/AC-1 — files: src/a.ts — verification: test REQ-001/AC-1\n- [ ] T-02: [BE] step 2 — REQ-001/AC-1 — files: src/a.ts — verification: test REQ-001/AC-1\n\n---\nTotal: 2 tasks | Size: S\n' "$c" > "$dir/tasks.md"
  git add -f "$dir/proposal.md" "$dir/design.md" "$dir/specs/demo.md" "$dir/tasks.md" >/dev/null
  git commit -q -m "docs: change $c $2" >/dev/null
}
EOF

# ------------------------------------------------------------------ fixtures
# fresh [config lines…]: a new origin, project, autopilot home, tracker state (GitHub)
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"
  : > "$LOG"; rm -f "$T/claude.calls" "$T/triage.once"; echo ready > "$T/triage.mode"
  printf '{"clock":0,"issues":[],"comments":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/ai/docs" "$P/src"; echo "# Architecture" > "$P/ai/docs/architecture.md"; echo demo > "$P/README.md"
  echo 'export const a = 1;' > "$P/src/a.ts"
  git -C "$P" add -f README.md ai/docs/architecture.md src/a.ts; git -C "$P" commit -q -m init; git -C "$P" push -q origin master 2>/dev/null
  { printf '%s\n' "$@"
    printf '%s\n' "tracker = github" "tracker.project = acme/app" "enabled = true" "schedule.window = 00:00-00:00" \
      "allowed_authors = alice,Bob" "budget.five_hour_usd = 100" "triage = always" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/ai/autopilot.conf"
  PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
  WTROOT="$PD/wt"
  mkdir -p "$PD"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  # no morning report in these tests (report.sh): its marker names a window far ahead
  echo 9999-12-31 > "$PD/report.last"
  : > "$S/usage.tsv"
}
SN=0
# issue <key> <author> <labels> <created> <title>
issue() {
  jq --arg k "$1" --arg a "$2" --arg l "$3" --arg c "$4" --arg t "$5" \
    '.issues += [{key: $k, author: $a, labels: ($l | split(",")), created: $c, title: $t, body: "Please \($t)", state: "open"}]' \
    "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}
labels_of() { jq -r --arg k "$1" '.issues[] | select(.key == $k) | .labels | sort | join(",")' "$STATE"; }
last_comment() { jq -r --arg k "$1" '[.comments[] | select(.key == $k)][-1].body // ""' "$STATE"; }
ncomments() { jq --arg k "$1" '[.comments[] | select(.key == $k)] | length' "$STATE"; }
person_label() {
  local k=$1 a; shift
  for a in "$@"; do
    case "$a" in
      +*) jq --arg k "$k" --arg l "${a#+}" '(.issues[] | select(.key == $k) | .labels) |= (. + [$l] | unique)' "$STATE" > "$STATE.tmp" ;;
      -*) jq --arg k "$k" --arg l "${a#-}" '(.issues[] | select(.key == $k) | .labels) |= map(select(. != $l))' "$STATE" > "$STATE.tmp" ;;
    esac
    mv "$STATE.tmp" "$STATE"
  done
}
person_comment() {
  jq --arg k "$1" --arg a "$2" --arg b "$3" '.clock += 1 | .comments += [{key: $k, author: $a, created: (1794830400 + .clock | todate), body: $b}]' \
    "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}
spend() { printf '%s\tproj\tX\tpropose\t%s\ts\n' "$NOW" "$1" >> "$H/ledger.tsv"; }
# inflight <change> <Status>: a worktree of this host with the change committed
inflight() {
  git -C "$P" worktree add -q -b "regent/$1" "$WTROOT/$1" master 2>/dev/null
  mkdir -p "$WTROOT/$1/.autopilot"; grep -qxF .autopilot/ "$P/.git/info/exclude" 2>/dev/null || echo .autopilot/ >> "$P/.git/info/exclude"
  (cd "$WTROOT/$1" && . "$T/lib.sh" && mkchange "$1" "$2")
}

# tick [env…] [-- tick options]: autopilot.sh tick in the project
tick() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" \
    "$BASH" "$AP" tick "$@" 2>&1)
  code=$?
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
writes() { grep -cE '^CALL (POST|PUT|PATCH|DELETE) ' "$LOG" | tr -d ' '; }
calls() { cat "$T/claude.calls" 2>/dev/null | grep -c "^CALL\$" | tr -d " "; }
args_has() { grep -qxF -- "ARG $1" "$T/claude.calls" && ok || bad "claude was not given: $1"; }

# ================================================================== triage = always
name="always: an untriaged new issue is triaged before its propose — no claim, no worktree of the issue"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
tick
expect_code 0
expect_has "PICK 1 triage est=0.40 remaining=100.00 size=M"
expect_has "TICK 0 phase=window picked=1 step=triage outcome=advanced spent=0.05"
expect_not "PICK 1 propose"
[ ! -d "$WTROOT/1-fix-ping" ] && ok || bad "a worktree of the issue was created"
[ -e "$WTROOT/_triage/.git" ] && ok || bad "no triage worktree"
grep -qx 'Please Fix ping' "$WTROOT/_triage/.autopilot/issue.md" && ok || bad "issue.md not in the triage worktree"
grep -q "^PWD $WTROOT/_triage\$" "$T/claude.calls" && ok || bad "the session did not run in the triage worktree"
expect_eq "$(git -C "$WTROOT/_triage" rev-parse HEAD)" "$(git -C "$P" rev-parse origin/master)"

name="ready: +size:<size>, one comment with the summary, the size, the type and the areas"
expect_eq "$(labels_of 1)" "regent,size:S"
expect_eq "$(ncomments 1)" 1
expect_eq "$(last_comment 1)" "Regent autopilot triage: Fix the ping answer. · size S · type bugfix (advisory: the labels decide) · areas src/a.ts"
grep -q "proj	1	triage	0.050000	tri" "$H/ledger.tsv" && ok || bad "triage cost not in the ledger"

name="the session gets only the three read tools, dontAsk, the model and the budget, and the JSON schema"
expect_eq "$(calls)" 1
args_has "--tools"; args_has "--allowedTools"
expect_eq "$(grep -c '^ARG Read,Grep,Glob$' "$T/claude.calls" | tr -d ' ')" 2
args_has "--model"; args_has "haiku"
args_has "--max-budget-usd"; args_has "0.40"
args_has "--permission-mode"; args_has "dontAsk"
args_has "--json-schema"
grep -q '^ARG {"type":"object".*"enum":\["S","M","L"\]' "$T/claude.calls" && ok || bad "schema argument"
if grep -qE '^ARG .*(Bash|Write|Edit)' "$T/claude.calls"; then bad "a writing tool on the command line"; else ok; fi
grep -q '^ARG Regent autopilot triage of a new issue' "$T/claude.calls" && ok || bad "triage prompt"

name="a triaged issue is not triaged again: its propose comes next, estimated by the triage's size"
rm -f "$T/claude.calls"
tick
expect_has "PICK 1 propose est=2.00 remaining=99.95 size=S"
expect_not "PICK 1 triage"

name="always: ordering follows the queue — a triaged issue first in the queue goes to propose before another's triage"
fresh
issue 1 alice regent,size:M,priority:high 2026-11-11T10:00:00Z "Triaged high"
issue 2 alice regent 2026-11-10T10:00:00Z "Untriaged"
tick
expect_has "PICK 1 propose est=4.00"
expect_not " triage "

name="always: the untriaged issue first in the queue is triaged first"
fresh
issue 1 alice regent,size:M 2026-11-11T10:00:00Z "Triaged"
issue 2 alice regent,priority:high 2026-11-10T10:00:00Z "Untriaged high"
tick
expect_code 0
expect_has "PICK 2 triage"
expect_eq "$(labels_of 2)" "priority:high,regent,size:S"
expect_eq "$(labels_of 1)" "regent,size:M"

name="not ready: the questions in a needs-human comment, +size +regent-needs-human, exit 3"
fresh
echo notready > "$T/triage.mode"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
tick
expect_code 3
expect_has "TICK 3 phase=window picked=1 step=triage outcome=needs-human"
expect_eq "$(labels_of 1)" "regent,regent-needs-human,regent-why:question,size:M"
c=$(last_comment 1)
printf '%s\n' "$c" | head -n 1 | grep -qxF '**Regent autopilot needs you** — triage: Who may call the endpoint?. **To do:** answer in a comment on the issue, then remove `regent-needs-human`.' && ok || bad "headline: $c"
printf '%s\n' "$c" | sed -n 3p | grep -qF 'Regent autopilot: needs a person (`triage`) — answer in a comment below, then remove the `regent-needs-human` label.' && ok || bad "needs-human comment head: $c"
printf '%s\n' "$c" | grep -qxF 'Regent autopilot triage: Add a rate-limited ping. · size M · type feature (advisory: the labels decide) · areas src/, ai/docs/' && ok || bad "triage line: $c"
printf '%s\n' "$c" | grep -qx '## NEEDS HUMAN' && ok || bad "NEEDS HUMAN heading: $c"
printf '%s\n' "$c" | grep -qx '1. Who may call the endpoint?' && ok || bad "question 1: $c"
printf '%s\n' "$c" | grep -qx '2. Which limit per minute?' && ok || bad "question 2: $c"
expect_eq "$(ncomments 1)" 1

name="… parked: skipped while regent-needs-human is on; no second triage"
rm -f "$T/claude.calls"
tick
expect_code 10
expect_has "SKIP 1 regent-needs-human"
expect_eq "$(calls)" 0

name="… answered and released: the propose starts with the answers in .autopilot/answers.md"
person_comment 1 alice "Only logged-in users; 60 per minute."
person_label 1 -regent-needs-human
tick
expect_has "PICK 1 propose est=4.00 remaining=99.95 size=M"
grep -q 'Only logged-in users; 60 per minute.' "$WTROOT/1-add-ping/.autopilot/answers"*.md 2>/dev/null && ok || bad "answers not handed to propose: $(ls "$WTROOT/1-add-ping/.autopilot/" 2>&1)"
grep -q '^ARG /regent:propose 1-add-ping — unattended; the request is in .autopilot/issue.md and the answers in .autopilot/answers.md$' "$T/claude.calls" \
  && ok || bad "propose prompt without the answers: $(grep '^ARG /regent' "$T/claude.calls")"

name="invalid result twice → failed: two sessions, no label, no comment, exit 3"
fresh
echo invalid > "$T/triage.mode"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
tick
expect_code 3
expect_eq "$(calls)" 2
expect_has "TICK 3 phase=window picked=1 step=triage outcome=failed spent=0.10"
expect_has "WARN  triage: session 1 gave no valid triage result"
expect_eq "$(writes)" 0
expect_eq "$(labels_of 1)" regent
grep -q '^1	' "$PD/triage-failed" && ok || bad "triage-failed not recorded"

name="… a failed triage is not repeated on this host: the issue goes to propose"
rm -f "$T/claude.calls"
tick
expect_has "PICK 1 propose"
expect_not "PICK 1 triage"

name="an invalid result, then a valid one → the retry counts: advanced"
fresh
echo invalid-once > "$T/triage.mode"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
tick
expect_code 0
expect_eq "$(calls)" 2
expect_eq "$(labels_of 1)" "regent,size:S"

name="a result outside the enum values is invalid (size XL)"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
out=$(printf '%s' '{"ready":true,"size":"XL","type":"bugfix","areas":[],"questions":[],"summary":"x"}' \
  | (HERE="$HERE/.."; . "$HERE/autopilot/step.sh"; triage_valid) && echo valid || echo invalid)
expect_eq "$out" invalid
out=$(printf '%s' '{"ready":false,"size":"S","type":"bugfix","areas":[],"questions":[],"summary":"x"}' \
  | (HERE="$HERE/.."; . "$HERE/autopilot/step.sh"; triage_valid) && echo valid || echo invalid)
expect_eq "$out" invalid
out=$(printf '%s' '{"ready":true,"size":"L","type":"refactor","areas":["a"],"questions":[],"summary":"x"}' \
  | (HERE="$HERE/.."; . "$HERE/autopilot/step.sh"; triage_valid) && echo valid || echo invalid)
expect_eq "$out" valid

# ================================================================== triage = leftover
name="leftover: with budget for a cycle step an untriaged issue goes straight to propose"
fresh "triage = leftover"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
tick
expect_has "PICK 1 propose est=4.00"
expect_not " triage "

name="leftover: a remainder below the cheapest cycle step (1.50 × 1.3) goes to a triage, after the skips"
fresh "triage = leftover"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
spend 99
tick
expect_code 0
expect_has "SKIP 1 propose est=4.00 × 1.3 > remaining=1.00"
expect_has "PICK 1 triage est=0.40 remaining=1.00"
expect_eq "$(labels_of 1)" "regent,size:S"
expect_eq "$(calls)" 1

name="leftover: a cycle step that fits (the free approve of a change in flight) comes before the triage"
fresh "triage = leftover"
issue 1 alice regent,regent-approved 2026-11-09T10:00:00Z "In flight"
issue 2 alice regent 2026-11-10T10:00:00Z "Untriaged"
inflight 1-in-flight Draft
spend 99
tick
expect_has "PICK 1 approve est=0.00"
expect_not "PICK 2 triage"
expect_eq "$(labels_of 2)" regent

name="leftover: nothing when the remainder is below triage.budget_usd — no session, exit 12"
fresh "triage = leftover"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
spend 99.7
tick
expect_code 12
expect_not "PICK"
expect_eq "$(calls)" 0
expect_eq "$(writes)" 0

name="leftover: a remainder that fits a cycle step's estimate is not used for triage"
fresh "triage = leftover"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
spend 98
tick
expect_code 12
expect_not "PICK 1 triage"

name="triage = off: never a triage"
fresh "triage = off"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
spend 99
tick
expect_code 12
expect_not " triage "

name="triage.budget_usd and triage.model reach the session"
fresh "triage.budget_usd = 0.25" "triage.model = sonnet"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
tick
expect_has "PICK 1 triage est=0.25"
args_has "sonnet"; args_has "0.25"

# ================================================================== shadow mode
name="shadow: a triage pick writes nothing; the next shadow tick assumes it ready and picks the propose"
fresh "mode = shadow"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
tick
expect_code 0
expect_has "PICK 1 triage"
expect_has "SHADOW 1 triage assumed done"
expect_eq "$(calls)" 0
expect_eq "$(writes)" 0
[ ! -d "$WTROOT/_triage" ] && ok || bad "shadow created the triage worktree"
tick
expect_has "PICK 1 propose"
expect_eq "$(calls)" 0

# ================================================================== triage <key> (H2)
# triage_cmd <args…>: autopilot.sh triage in the project, the environment of tick
triage_cmd() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" \
    "$BASH" "$AP" triage "$@" 2>&1)
  code=$?
}

name="triage <key>: with triage = off and a size label — the session's lines, the result JSON, OUTCOME, nothing on the tracker"
fresh "triage = off"
issue 1 alice regent,size:M 2026-11-10T10:00:00Z "Fix ping"
triage_cmd 1
expect_code 0
expect_has "INFO session: triage of 1, session 1 of 2"
expect_has '{"ready":true,"size":"S","type":"bugfix","areas":["src/a.ts"],"questions":[],"summary":"Fix the ping answer."}'
expect_has "OUTCOME advanced triage "
expect_has "TRIAGE 1 advanced spent=0.05"
expect_eq "$(writes)" 0
expect_eq "$(labels_of 1)" "regent,size:M"
expect_eq "$(ncomments 1)" 0
expect_eq "$(calls)" 1
grep -q " proj TRIAGE 1 advanced spent=0.05\$" "$H/ticks.log" && ok || bad "no TRIAGE line in ticks.log: $(cat "$H/ticks.log" 2>&1)"
awk -F '\t' '$2 == "proj" && $3 == "1" && $4 == "triage" && $7 ~ /^[0-9]+-[0-9]+$/ { f = 1 } END { exit !f }' "$H/ledger.tsv" \
  && ok || bad "the triage's ledger line has no tick id: $(cat "$H/ledger.tsv")"
[ -d "$PD/lock" ] && bad "the lock stayed" || ok

name="triage <key>: not ready → exit 3, no tracker write; failed → exit 3, triage-failed untouched"
fresh "triage = off"
echo notready > "$T/triage.mode"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
triage_cmd 1
expect_code 3
expect_has "OUTCOME needs-human triage "
expect_has '"questions":["Who may call the endpoint?","Which limit per minute?"]'
expect_eq "$(writes)" 0
expect_eq "$(labels_of 1)" regent
echo invalid > "$T/triage.mode"
triage_cmd 1
expect_code 3
expect_has "OUTCOME failed triage "
expect_has "TRIAGE 1 failed spent=0.10"
expect_eq "$(writes)" 0
[ -e "$PD/triage-failed" ] && bad "triage-failed written without --post" || ok

name="triage <key> --post: labels and comment exactly as a tick — ready, then not ready"
fresh "triage = off"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
triage_cmd 1 --post
expect_code 0
expect_eq "$(labels_of 1)" "regent,size:S"
expect_eq "$(last_comment 1)" "Regent autopilot triage: Fix the ping answer. · size S · type bugfix (advisory: the labels decide) · areas src/a.ts"
echo notready > "$T/triage.mode"
issue 2 alice regent 2026-11-10T11:00:00Z "Add ping"
triage_cmd --post 2
expect_code 3
expect_eq "$(labels_of 2)" "regent,regent-needs-human,regent-why:question,size:M"
last_comment 2 | grep -qx '## NEEDS HUMAN' && ok || bad "no NEEDS HUMAN comment: $(last_comment 2)"

name="triage <key>: a key outside the queue (a foreign author, a parked issue, no such issue) → exit 2, no session"
fresh
issue 1 mallory regent 2026-11-10T10:00:00Z "Foreign"
issue 2 alice regent,regent-needs-human 2026-11-10T10:00:00Z "Parked"
triage_cmd 1
expect_code 2
expect_has "ERROR 1 is not an opted-in issue of an allowed author"
triage_cmd 2
expect_code 2
expect_has "ERROR 2 is not an opted-in issue of an allowed author"
expect_has "INFO the queue: SKIP 2 regent-needs-human"
triage_cmd 9
expect_code 2
expect_eq "$(calls)" 0
expect_eq "$(writes)" 0

name="triage <key>: the kill switch → 11, a held lock → 11, a remainder below triage.budget_usd → 12, shadow mode → 2"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
echo "stopped" > "$H/STOP"
triage_cmd 1
expect_code 11
expect_has "kill switch set"
rm -f "$H/STOP"
mkdir -p "$PD/lock"; echo "otherhost 4242 $NOW" > "$PD/lock/owner"
triage_cmd 1
expect_code 11
expect_has "INFO locked by otherhost pid 4242"
rmdir_lock() { rm -f "$PD/lock/owner"; rmdir "$PD/lock"; }
rmdir_lock
spend 99.7
triage_cmd 1
expect_code 12
expect_has "below triage.budget_usd \$0.40, no triage"
expect_eq "$(calls)" 0
fresh "mode = shadow"
issue 1 alice regent 2026-11-10T10:00:00Z "Fix ping"
triage_cmd 1
expect_code 2
expect_has "ERROR triage spends; not in shadow mode"
expect_eq "$(calls)" 0
triage_cmd
expect_code 2

echo "autopilot-triage.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
