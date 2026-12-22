#!/usr/bin/env bash
# Tests for autopilot's idle chores (docs/autopilot.md#idle-chores): `stale` creating its issue, updating it with a
# comment only when the list changed, staying silent (same list, an empty list, an issue a person closed with the same
# list); the idle.every_days throttle; no chore while an issue is runnable or when the budget is below the estimate, nor
# above wip.max_open_mrs; `dependency-update` end to end with a fake claude (its branch exempt from the dependency park
# rule, the green `make check` after the last commit, the MR), nothing to update, no green make check (an attempt, the
# chore in flight goes on), shadow mode.
# A stateful fake `curl` first on PATH serves a GitLab tracker from a JSON state file; a local bare repo is origin.
# No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-chores.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-chores-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-chores.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC LC_ALL=C
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
DAY=86400
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"

# ------------------------------------------------------------------ fake tracker (curl)
# State: {clock, issues: [{key, title, body, author, labels, created, state}], comments: [{key, author, created, body}],
# mrs: [{num, source, target, title, body, state}]}. Log: `CALL <method> <url>`.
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
qp() { printf '&%s&' "$query" | sed -n "s/.*&$1=\([^&]*\)&.*/\1/p" | sed -e 's/%2F/\//g'; }
page=$(qp page); [ -n "$page" ] || page=1
upd() { jq "$@" "$S" > "$S.tmp" && mv "$S.tmp" "$S"; }
tick_clock() { upd '.clock += 1'; jq -r '1794830400 + .clock | todate' "$S"; }
status=200; body=""
GL='https://git\.example\.com/api/v4/projects/acme%2Fapp'
if [ "$method" = GET ] && [[ $path =~ ^$GL/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | select(.state == "open") | {iid: (.key | tonumber), state: "opened", title, description: .body,
              author: {username: .author}, created_at: .created, updated_at: .created, labels}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '.issues[] | select(.key == $k) | {iid: (.key | tonumber), title, description: .body,
          state: (if .state == "open" then "opened" else "closed" end)}' "$S")
  [ -n "$body" ] || { status=404; body='{"message":"404 Not found"}'; }
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)/notes$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {author: {username: .author}, created_at: .created, body, system: false}]' "$S"); fi
elif [ "$method" = POST ] && [[ $path =~ ^$GL/issues/([0-9]+)/notes$ ]]; then
  k=${BASH_REMATCH[1]}; t=$(tick_clock)
  upd --arg k "$k" --arg t "$t" --slurpfile d "$data" '.comments += [{key: $k, author: "bot", created: $t, body: $d[0].body}]'
  status=201; body=$(jq -n --arg t "$t" '{created_at: $t}')
elif [ "$method" = POST ] && [[ $path =~ ^$GL/issues$ ]]; then
  t=$(tick_clock)
  upd --arg t "$t" --slurpfile d "$data" '.issues += [{key: ([.issues[].key | tonumber] + [100] | max + 1 | tostring), author: "bot",
        labels: ($d[0].labels // "" | split(",") | map(select(. != ""))), created: $t, title: $d[0].title,
        body: $d[0].description, state: "open"}]'
  status=201; body=$(jq '.issues[-1] | {iid: (.key | tonumber)}' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^$GL/labels/ ]]; then body='{"name":"x"}'
elif [ "$method" = PUT ] && [[ $path =~ ^$GL/issues/([0-9]+)$ ]]; then body='{}'
elif [ "$method" = GET ] && [[ $path =~ ^$GL/merge_requests$ ]]; then
  src=$(qp source_branch)
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg s "$src" '[.mrs[] | select(.state == "open") | select($s == "" or .source == $s)
          | {iid: .num, source_branch: .source, target_branch: .target, title, description: .body, state: "opened",
             web_url: "https://git.example.com/acme/app/-/merge_requests/\(.num)"}]' "$S"); fi
elif [ "$method" = PUT ] && [[ $path =~ ^$GL/merge_requests/([0-9]+)$ ]]; then
  n=${BASH_REMATCH[1]}
  upd --argjson n "$n" --slurpfile d "$data" '(.mrs[] | select(.num == $n)) |= (. + ({title: $d[0].title, body: $d[0].description} | with_entries(select(.value != null))))'
  body=$(jq -n --argjson n "$n" '{iid: $n, web_url: "https://git.example.com/acme/app/-/merge_requests/\($n)"}')
elif [ "$method" = POST ] && [[ $path =~ ^$GL/merge_requests$ ]]; then
  upd --slurpfile d "$data" '.mrs += [{num: (.mrs | length + 1), source: $d[0].source_branch, target: $d[0].target_branch,
        title: $d[0].title, body: $d[0].description, state: "open"}]'
  body=$(jq '.mrs[-1] | {iid: .num, web_url: "https://git.example.com/acme/app/-/merge_requests/\(.num)"}' "$S")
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
# `/regent:dependency-update …`: $FAKE_SCENARIO (a file) when set — else bumps left-pad in package.json, commits, and the
# stream shows the commit, then a green `make check`
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
echo "ARGS $*" >> "$FAKE_T/claude.calls"
echo "ENV step=${REGENT_AUTOPILOT_STEP:-unset} change=${REGENT_AUTOPILOT_CHANGE:-unset}" >> "$FAKE_T/claude.calls"
echo '{"type":"system","subtype":"init"}'
use() { jq -cn --arg id "$1" --arg c "$2" '{type: "assistant", message: {content: [{type: "tool_use", id: $id, name: "Bash", input: {command: $c}}]}}'; }
res() { jq -cn --arg id "$1" --argjson e "$2" '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $id, is_error: $e, content: "x"}]}}'; }
result() { jq -cn --arg t "$1" '{type: "result", subtype: "success", is_error: false, total_cost_usd: 2.5, session_id: "s", result: $t, errors: [], permission_denials: []}'; }
bump() {
  printf '{"name":"app","dependencies":{"left-pad":"1.3.0"}}\n' > package.json
  git add package.json && git commit -q -m "chore: update left-pad to 1.3.0" >/dev/null
  use t1 "git commit -m chore -- package.json"; res t1 false
}
if [ -n "${FAKE_SCENARIO:-}" ] && [ -f "$FAKE_SCENARIO" ]; then . "$FAKE_SCENARIO"; exit 0; fi
bump
use t2 "make check"; res t2 false
result "## Dependency update: security-only on regent/chore-deps
| Package | From → To | Category | Result | Commit / reason |
| left-pad | 1.0.0 → 1.3.0 | 🔴 CVE-1 | updated | abc1234 |
Remaining audit findings: none

AUTOPILOT: DONE"
EOF
chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"; SC=""; TNOW=$NOW
  : > "$LOG"; rm -f "$T/claude.calls"
  printf '{"clock":0,"issues":[],"comments":[],"mrs":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  git -C "$S/origin.git" config receive.advertisePushOptions true
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/ai/docs" "$P/src" "$P/ai/changes/archive/2026-11-01-add-ping"
  echo "# Architecture" > "$P/ai/docs/architecture.md"; echo demo > "$P/README.md"
  printf '{"name":"app","dependencies":{"left-pad":"1.0.0"}}\n' > "$P/package.json"
  printf 'export const a = 1;\n' > "$P/src/a.ts"
  printf '# Proposal: add-ping\n\n| Field | Value |\n|-------|-------|\n| Status | Approved |\n| Ticket | NONE |\n' > "$P/ai/changes/archive/2026-11-01-add-ping/proposal.md"
  printf '# Design\n\n### Affected Files\n\n| Layer | Changes | Files |\n|-------|---------|-------|\n| Domain | ping | `src/a.ts` |\n' > "$P/ai/changes/archive/2026-11-01-add-ping/design.md"
  git -C "$P" add -f README.md package.json ai/docs/architecture.md src/a.ts ai/changes/archive/2026-11-01-add-ping/proposal.md \
    ai/changes/archive/2026-11-01-add-ping/design.md
  GIT_COMMITTER_DATE="2026-10-30T10:00:00Z" GIT_AUTHOR_DATE="2026-10-30T10:00:00Z" git -C "$P" commit -q -m init
  git -C "$P" push -q origin master 2>/dev/null
  set -- "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = acme/app" "$@"
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "autonomy = mr" "schedule.window = 00:00-00:00" "allowed_authors = alice" "idle.chores = stale" \
      "budget.five_hour_usd = 100" "budget.per_task_usd = 50" "triage = off" "sync_base = off" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/ai/autopilot.conf"
  PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
  mkdir -p "$H"
  : > "$S/usage.tsv"
}
SN=0
jqs() { jq "$@" "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; }
# outside <subject>: a commit on origin/master touching src/a.ts outside the cycle (after the archive day)
outside() {
  printf '// %s\n' "$1" >> "$P/src/a.ts"
  git -C "$P" add src/a.ts; git -C "$P" commit -q -m "$1"; git -C "$P" push -q origin master 2>/dev/null
}
STITLE="Regent: files changed outside the cycle"
stale_issues() { jq -r --arg t "$STITLE" '[.issues[] | select(.title == $t)] | length' "$STATE"; }
stale_key() { jq -r --arg t "$STITLE" '[.issues[] | select(.title == $t and .state == "open")][-1].key // ""' "$STATE"; }
comments_of() { jq -r --arg k "$1" '.comments[] | select(.key == $k) | .body' "$STATE"; }
ncomments() { jq --arg k "$1" '[.comments[] | select(.key == $k)] | length' "$STATE"; }
scenario() { SC="$S/sc-$1.sh"; printf '%s\n' "$2" > "$SC"; }
calls() { if [ -f "$T/claude.calls" ]; then grep -c '^ARGS' "$T/claude.calls" | tr -d ' '; else echo 0; fi; }

tick() {
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$TNOW" $((TNOW + 3600)) > "$S/limits.json"
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$TNOW" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET \
    FAKE_STATE="$STATE" FAKE_LOG="$LOG" FAKE_SCENARIO="$SC" FAKE_T="$T" "$@" "$BASH" "$AP" tick 2>&1)
  code=$?
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }

# ================================================================== stale
name="stale: an empty queue picks the chore; a commit outside the cycle → the issue, labeled regent-chore"
fresh
outside "fix: tweak a by hand"
tick
expect_code 0
expect_has "PICK chore-stale stale est=0.00"
expect_eq "$(stale_issues)" 1
K=$(stale_key)
expect_eq "$(jq -r --arg k "$K" '.issues[] | select(.key == $k) | .labels | join(",")' "$STATE")" "regent-chore"
jq -r --arg k "$K" '.issues[] | select(.key == $k) | .body' "$STATE" | grep -q '^- 2026-11-01-add-ping: [0-9a-f]\{8\} .* fix: tweak a by hand — change files touched outside the SDD cycle$' \
  && ok || bad "body: $(jq -r --arg k "$K" '.issues[] | select(.key == $k) | .body' "$STATE")"
[ "$(cat "$PD/chore.stale")" = "$NOW" ] && ok || bad "no timestamp"
name="the every_days throttle: the next tick does not run it"
tick
expect_code 10
expect_has "SKIP chore-stale idle chore: ran 0 d ago (idle.every_days = 7)"
expect_eq "$(stale_issues)" 1
name="a week later, the same list: the open issue is found by its title — silent"
TNOW=$((NOW + 7 * DAY)) tick
expect_code 0
expect_has "INFO stale: the list on issue $K is unchanged"
expect_eq "$(stale_issues)" 1
expect_eq "$(ncomments "$K")" 0
name="a changed list: one comment with the new list, no new issue"
outside "fix: another manual change"
TNOW=$((NOW + 14 * DAY)) tick
expect_code 0
expect_eq "$(stale_issues)" 1
expect_eq "$(ncomments "$K")" 1
comments_of "$K" | grep -q '^Regent autopilot: files changed outside the cycle — the list changed' && ok || bad "comment: $(comments_of "$K")"
comments_of "$K" | grep -qF 'fix: another manual change' && ok || bad "the new commit is not listed"
name="a person closed the issue; the same list → silent (no new issue)"
jqs --arg k "$K" '(.issues[] | select(.key == $k) | .state) = "closed"'
TNOW=$((NOW + 21 * DAY)) tick
expect_eq "$(stale_issues)" 1
expect_has "INFO stale: unchanged since the last report"
name="… a changed list after that → a new issue"
outside "fix: a third one"
TNOW=$((NOW + 28 * DAY)) tick
expect_eq "$(stale_issues)" 2

name="stale: nothing outside the cycle → no issue, the chore still counts as run"
fresh
tick
expect_code 0
expect_has "INFO stale: no file of an archived change was touched outside the cycle"
expect_eq "$(stale_issues)" 0
[ -f "$PD/chore.stale" ] && ok || bad "no timestamp"

name="no chore while an issue is runnable"
fresh "mode = shadow"
outside "fix: tweak"
jqs '.issues += [{key: "1", author: "alice", labels: ["regent"], created: "2026-11-10T10:00:00Z", title: "Ping", body: "x", state: "open"}]'
tick
expect_has "PICK 1 propose"
expect_not "PICK chore"
name="… nor while an issue waits only for wip (it is runnable)"
fresh "wip.max_open_mrs = 1"
jqs '.issues += [{key: "1", author: "alice", labels: ["regent"], created: "2026-11-10T10:00:00Z", title: "Ping", body: "x", state: "open"}]'
jqs '.mrs += [{num: 1, source: "regent/9-x", target: "master", title: "x", body: "", state: "open"}]'
tick
expect_code 10
expect_has "SKIP 1 wip"
expect_not "PICK chore"
name="… but a blocked issue is not runnable: the chore runs"
fresh "mode = shadow"
jqs '.issues += [{key: "1", author: "alice", labels: ["regent"], created: "2026-11-10T10:00:00Z", title: "Ping", body: "Blocked by: #50", state: "open"},
                 {key: "50", author: "alice", labels: ["other"], created: "2026-11-10T10:00:00Z", title: "x", body: "x", state: "open"}]'
tick
expect_has "SKIP 1 blocked by 50"
expect_has "PICK chore-stale stale"

# ================================================================== dependency-update
D="chore-deps-2026-11-16"
name="dependency-update: the budget below its estimate (an M apply: 6 × 1.50) → no chore"
fresh "idle.chores = dependency-update" "budget.five_hour_usd = 10"
tick
expect_code 10
expect_has "SKIP $D dependency-update est=9.00 × 1.3 > remaining=10.00"
expect_eq "$(calls)" 0
name="dependency-update: wip.max_open_mrs reached → no chore"
fresh "idle.chores = dependency-update" "wip.max_open_mrs = 1"
jqs '.mrs += [{num: 1, source: "regent/9-x", target: "master", title: "x", body: "", state: "open"}]'
tick
expect_code 10
expect_has "SKIP $D dependency-update wip: 1 open MRs"

name="dependency-update end to end: the session on regent/$D (apply profile), a changed manifest not parked, the MR"
fresh "idle.chores = stale,dependency-update"
TNOW=$NOW
mkdir -p "$PD"; printf '%s\n' "$NOW" > "$PD/chore.stale"
tick
expect_code 0
expect_has "PICK $D dependency-update est=9.00"
grep -qx -- "ARGS -p /regent:dependency-update — unattended, on branch regent/$D .*" "$T/claude.calls" && ok || bad "prompt: $(head -n 1 "$T/claude.calls")"
grep -q "ENV step=dependency-update change=" "$T/claude.calls" && ok || bad "the write profile not exported"
expect_has "OUTCOME advanced dependency-update"
expect_not "park rule"
expect_eq "$(git -C "$S/origin.git" log -1 --format=%s "regent/$D")" "chore: update left-pad to 1.3.0"
expect_eq "$(jq -r '.mrs[-1].title' "$STATE")" "chore: update dependencies ($(date -u -r "$NOW" +%Y-%m-%d 2>/dev/null || date -u -d "@$NOW" +%Y-%m-%d))"
jq -r '.mrs[-1].body' "$STATE" | grep -qF '| left-pad | 1.0.0 → 1.3.0 |' && ok || bad "MR body: $(jq -r '.mrs[-1].body' "$STATE")"
[ -e "$PD/wt/$D" ] && bad "the worktree stays" || ok
[ "$(cat "$PD/chore.dependency-update")" = "$NOW" ] && ok || bad "no timestamp"

name="dependency-update: nothing to update (no commit) → none: no MR, the branch deleted"
fresh "idle.chores = dependency-update"
scenario none 'result "Nothing approved: no vulnerable package.

AUTOPILOT: DONE"'
tick
expect_code 0
expect_has "INFO dependency-update: nothing to update"
expect_eq "$(jq '.mrs | length' "$STATE")" 0
git -C "$P" show-ref -q --verify "refs/heads/regent/$D" && bad "the branch stays" || ok

name="dependency-update: a commit without a green make check after it → an attempt; the chore in flight goes on next tick"
fresh "idle.chores = dependency-update"
scenario red 'bump; use t2 "make check"; res t2 true; result "Done.

AUTOPILOT: DONE"'
tick
expect_code 3
expect_has "OUTCOME retry dependency-update"
grep -q 'no green `make check` after the last commit' "$PD/wt/$D/.autopilot/"dependency-update-*.report.md && ok || bad "WHY"
SC=""
TNOW=$((NOW + 600)) tick
expect_has "PICK $D dependency-update"
expect_has "OUTCOME advanced dependency-update"

name="dependency-update: NEEDS HUMAN with commits → a draft MR with the report; no commits → no MR"
fresh "idle.chores = dependency-update"
scenario nh 'bump; use t2 "make check"; res t2 false; result "## NEEDS HUMAN
1. lodash 4.17.20 has a high finding only 5.0.0 fixes — recommended: upgrade by hand

AUTOPILOT: NEEDS HUMAN"'
tick
expect_code 3
expect_eq "$(jq -r '.mrs[-1].title' "$STATE")" "Draft: chore: update dependencies (2026-11-16)"
jq -r '.mrs[-1].body' "$STATE" | grep -qF 'lodash 4.17.20 has a high finding' && ok || bad "MR body: $(jq -r '.mrs[-1].body' "$STATE")"

# ================================================================== shadow mode
name="shadow: a chore is picked once and assumed done; throttled after; nothing written"
fresh "mode = shadow" "idle.chores = stale,dependency-update"
: > "$LOG"
tick
expect_code 0
expect_has "PICK chore-stale stale"
expect_has "SHADOW chore-stale stale"
tick
expect_has "SKIP chore-stale idle chore: ran 0 d ago"
expect_has "PICK $D dependency-update"
[ -e "$PD/wt" ] && bad "a worktree in shadow mode" || ok
grep -q 'CALL \(PUT\|POST\)' "$LOG" && bad "a tracker write in shadow mode" || ok
[ -f "$PD/chore.stale" ] && bad "a live timestamp written in shadow mode" || ok

echo "autopilot-chores.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
