#!/usr/bin/env bash
# Tests for the autopilot shadow mode and the estimate report (scripts/autopilot/shadow.sh, `autopilot.sh tick
# --shadow`, `shadow-report`, `shadow-reset`, `estimates`). A fake `curl` first on PATH serves a GitHub tracker from a
# JSON state file and logs every call; a fake `claude` and a logging `git` wrapper record that they ran; a local bare
# repo is origin. No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-shadow.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-shadow-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-shadow.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
REAL_GIT=$(command -v git)
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"

# ------------------------------------------------------------------ fakes
# curl: GitHub issues from $FAKE_STATE ({clock, issues: [{key, title, body, author, labels, created, state}],
# comments: [{key, author, created, body}], mrs: []}); every call logged as `CALL <method> <url>` in $FAKE_LOG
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
status=200; body=""
GH='https://api\.github\.com/repos/acme/app'
if [ "$method" = GET ] && [[ $path =~ ^$GH/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | select(.state == "open") | {number: (.key | tonumber), state, title, body, user: {login: .author},
              created_at: .created, labels: [.labels[] | {name: .}], type: {id: 1, name: "Task"}}]' "$S"); fi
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
elif [ "$method" = DELETE ] && [[ $path =~ ^$GH/issues/([0-9]+)/labels/(.+)$ ]]; then body='[]'
elif [ "$method" = POST ] && [[ $path =~ ^$GH/issues/([0-9]+)/comments$ ]]; then
  k=${BASH_REMATCH[1]}; upd '.clock += 1'; t=$(jq -r '1794830400 + .clock | todate' "$S")
  upd --arg k "$k" --arg t "$t" --slurpfile d "$data" '.comments += [{key: $k, author: "bot", created: $t, body: $d[0].body}]'
  status=201; body=$(jq -n --arg t "$t" '{created_at: $t}')
elif [ "$method" = GET ] && [[ $path =~ ^$GH/pulls$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else body=$(jq '[.mrs[] | {number: .num, head: {ref: .source}}]' "$S"); fi
else
  status=404; body='{"message":"Not Found"}'; echo "UNMATCHED $method $url" >> "$FAKE_LOG"
fi
printf '%s' "$body" > "$out"
[ -n "$w" ] && printf '%s' "$status"
[ "$status" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"

# claude: records the call; a session result that changed nothing (the runner judges it a retry)
cat > "$T/bin/claude" <<EOF
#!/bin/bash
echo "ARGS \$*" >> "$T/claude.calls"
echo '{"type":"system","subtype":"init"}'
jq -cn '{type: "result", subtype: "success", is_error: false, total_cost_usd: 0.5, session_id: "s", result: "x\nAUTOPILOT: DONE",
  errors: [], permission_denials: []}'
EOF
chmod +x "$T/bin/claude"

# git: every call logged with its arguments, then the real git
cat > "$T/bin/git" <<EOF
#!/bin/bash
echo "\$*" >> "$T/git.calls"
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$T/bin/git"

# ------------------------------------------------------------------ fixtures
# fresh [config lines…]: a new origin, project, autopilot home, tracker state; GitHub, autonomy = mr, mode = shadow
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"
  : > "$LOG"; rm -f "$T/claude.calls" "$T/git.calls"
  printf '{"clock":0,"issues":[],"comments":[],"mrs":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/ai/docs"; echo "# Architecture" > "$P/ai/docs/architecture.md"; echo demo > "$P/README.md"
  git -C "$P" add -f README.md ai/docs/architecture.md; git -C "$P" commit -q -m init; git -C "$P" push -q origin master 2>/dev/null
  set -- "tracker = github" "tracker.project = acme/app" "$@"
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "autonomy = mr" "mode = shadow" "schedule.window = 00:00-00:00" "allowed_authors = alice" \
      "budget.five_hour_usd = 100" "budget.weekly_usd = 150" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/ai/autopilot.conf"
  PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
  SD="$H/shadow/$(basename "$PD")"
  mkdir -p "$H"
  # the real ledger holds another project's spend: shadow mode must neither read nor change it
  printf '%s\tother\tX\tpropose\t90.000000\ts\n' "$NOW" > "$H/ledger.tsv"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
}
SN=0
# issue <key> <author> <labels> <created> <title>
issue() {
  jq --arg k "$1" --arg a "$2" --arg l "$3" --arg c "$4" --arg t "$5" \
    '.issues += [{key: $k, author: $a, labels: ($l | split(",")), created: $c, title: $t, body: "Please \($t)", state: "open"}]' \
    "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}
person_label() {
  jq --arg k "$1" --arg l "$2" '(.issues[] | select(.key == $k) | .labels) |= (. + [$l] | unique)' "$STATE" > "$STATE.tmp" \
    && mv "$STATE.tmp" "$STATE"
}
setconf() { printf '%s\n' "$@" >> "$P/ai/autopilot.conf"; }
setmode() { grep -v '^mode = ' "$P/ai/autopilot.conf" > "$P/ai/autopilot.conf.tmp"; mv "$P/ai/autopilot.conf.tmp" "$P/ai/autopilot.conf"; setconf "mode = $1"; }

# ap <args…>: autopilot.sh in the project, the fakes first on PATH (by absolute path); TNOW overrides the time
ap() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="${TNOW:-$NOW}" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" \
    "$BASH" "$AP" "$@" 2>&1)
  code=$?
}
# snapshot: every path outside the autopilot home and the fake curl's log, with a checksum of each file
snapshot() {
  (cd "$S" && find . \( -path ./aphome -o -name 'curl.log*' \) -prune -o -print | LC_ALL=C sort | while IFS= read -r f; do
    if [ -f "$f" ]; then printf '%s %s\n' "$f" "$(cksum < "$f")"; else printf '%s\n' "$f"; fi
  done; cd "$T/home" && find . -type f -exec cksum {} + | LC_ALL=C sort)
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
writes() { grep -cvE '^(CALL GET |DATA )' "$LOG" | tr -d ' '; }
git_writes() { cat "$T/git.calls" 2>/dev/null | grep -cE '(^| )(push|commit|fetch|worktree|branch|checkout|switch|reset|merge|rebase|add|tag|update-ref|config|stash|clone|init|gc|rm|mv)( |$)' | tr -d ' '; }

# ================================================================== a shadow night
name="shadow night: three ticks advance one issue propose → apply → apply"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
cp "$H/ledger.tsv" "$S/real-ledger.before"
before=$(snapshot)
ap tick
expect_code 0
expect_has "INFO shadow mode: nothing is written outside $SD"
expect_has "INFO probe skipped (shadow mode)"
expect_has "PICK 1 propose est=4.00 remaining=100.00 size=M"
expect_has "SHADOW 1 propose assumed done at est=4.00"
expect_has "TICK 0 phase=window picked=1 step=propose outcome=shadow spent=4.00 remaining=96.00 foreign=0"
ap tick
expect_code 0
expect_has "PICK 1 apply est=1.50 remaining=96.00 tasks=1 size=M"
expect_has "TICK 0 phase=window picked=1 step=apply outcome=shadow spent=1.50 remaining=94.50"
ap tick
expect_has "PICK 1 apply est=1.50 remaining=94.50 tasks=2 size=M"
expect_eq "$(cut -f1-4 "$SD/state.tsv" | tr '\t' ' ' | tr '\n' '|')" "1 1-add-ping propose 4.00|1 1-add-ping apply 1.50|1 1-add-ping apply 1.50|"
expect_eq "$(awk -F '\t' '{ print $3, $4, $5, $6 }' "$SD/ledger.tsv" | tr '\n' '|')" "1 propose 4.00 shadow|1 apply 1.50 shadow|1 apply 1.50 shadow|"

name="… the tracker saw only reads, claude never started, git wrote nothing, nothing changed outside the home"
expect_eq "$(writes)" 0
grep -q '^CALL GET https://api.github.com/repos/acme/app/issues?' "$LOG" && ok || bad "no list call: $(cat "$LOG")"
[ -e "$T/claude.calls" ] && bad "claude started: $(cat "$T/claude.calls")" || ok
expect_eq "$(git_writes)" 0
expect_eq "$(snapshot)" "$before"
[ -e "$PD/wt" ] && bad "a worktree appeared" || ok
cmp -s "$H/ledger.tsv" "$S/real-ledger.before" && ok || bad "the real ledger changed"
[ -e "$H/ticks.log" ] && bad "a shadow tick wrote ticks.log: $(cat "$H/ticks.log")" || ok
expect_eq "$(cut -f4 "$SD/shadow.log" | awk '{ print $1 }' | tr '\n' ' ')" "PICK SHADOW TICK PICK SHADOW TICK PICK SHADOW TICK "

name="the shadow plan goes on to verify and deliver (S: two tasks), then the issue is done"
fresh
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Small"
for i in 1 2 3 4 5; do ap tick; done
expect_has "PICK 1 deliver est=0.00"
expect_eq "$(cut -f3 "$SD/state.tsv" | tr '\n' ' ')" "propose apply apply verify deliver "
ap tick
expect_code 10
expect_has "SKIP 1 shadow: delivered (the MR would be open)"

name="archive = in-mr: the shadow plan goes verify → archive → deliver, the archive estimated by its size"
fresh "archive = in-mr"
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Small"
for i in 1 2 3 4 5 6; do ap tick; done
expect_has "PICK 1 deliver est=0.00"
expect_eq "$(cut -f3 "$SD/state.tsv" | tr '\n' ' ')" "propose apply apply verify archive deliver "
grep -q "PICK 1 archive est=1.00 remaining=" "$SD/shadow.log" && ok || bad "no archive pick of 1.00 in shadow.log: $(cat "$SD/shadow.log")"
expect_eq "$(awk -F '\t' '$4 == "archive" { print $5 }' "$SD/ledger.tsv")" "1.00"
ap tick
expect_code 10
expect_has "SKIP 1 shadow: delivered (the MR would be open)"
expect_eq "$(writes)" 0
[ -e "$T/claude.calls" ] && bad "claude started: $(cat "$T/claude.calls")" || ok
name="… without in-mr the same plan has no archive step"
fresh
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Small"
for i in 1 2 3 4 5; do ap tick; done
expect_eq "$(cut -f3 "$SD/state.tsv" | tr '\n' ' ')" "propose apply apply verify deliver "

name="autonomy = spec: propose → spec-review, then waiting for regent-approved; approve → apply"
fresh "autonomy = spec"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
ap tick; ap tick
expect_has "PICK 1 spec-review est=0.00"
ap tick
expect_code 10
expect_has "SKIP 1 shadow: regent-spec-review (waiting for regent-approved)"
person_label 1 regent-approved
ap tick
expect_has "PICK 1 approve est=0.00"
ap tick
expect_has "PICK 1 apply est=1.50"
expect_eq "$(writes)" 0

name="wip: the MRs a shadow run opened count against wip.max_open_mrs"
fresh "wip.max_open_mrs = 1" "autonomy = spec"
issue 1 alice regent 2026-11-10T10:00:00Z "First"
issue 2 alice regent 2026-11-11T10:00:00Z "Second"
ap tick; ap tick
expect_has "PICK 1 spec-review"
ap tick
expect_code 10
expect_has "SKIP 2 wip: 1 open MRs (wip.max_open_mrs = 1)"

# ================================================================== limits from the shadow ledger
name="the shadow ledger blocks further picks when the budget is used; exit 12 and a BLOCK line"
fresh "budget.five_hour_usd = 5.5"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
ap tick
expect_code 0
expect_has "PICK 1 propose est=4.00 remaining=5.50"
ap tick
expect_code 12
expect_has "SKIP 1 apply est=1.50 × 1.3 > remaining=1.50"
expect_has "TICK 12 phase=window picked=- step=- outcome=- spent=0.00 remaining=1.50"
grep -q "BLOCK no-fit remaining=1.50" "$SD/shadow.log" && ok || bad "BLOCK line: $(cat "$SD/shadow.log")"
cmp -s "$H/ledger.tsv" <(printf '%s\tother\tX\tpropose\t90.000000\ts\n' "$NOW") && ok || bad "the real ledger changed"

name="… a used-up shadow budget: reason budget-5h, while the real ledger (90 of 100 spent) is not read"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
mkdir -p "$SD"; printf '%s\tproj\t9\tpropose\t100\tshadow\n' "$NOW" > "$SD/ledger.tsv"
ap tick
expect_code 12
expect_has "INFO limits: budget-5h"
grep -q "BLOCK budget-5h remaining=0.00" "$SD/shadow.log" && ok || bad "BLOCK line: $(cat "$SD/shadow.log")"
rm -f "$SD/ledger.tsv"
ap tick
expect_has "remaining=100.00"

# ================================================================== the guard
name="guard: every writing call fails loudly in shadow mode; the reads pass"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" REGENT_AUTOPILOT_NOW="$NOW" \
  REGENT_TRACKER_TOKEN=tok FAKE_STATE="$STATE" FAKE_LOG="$LOG" "$BASH" -c '
  . "$1"; config_load >/dev/null; shadow_start
  trk list >/dev/null; echo "list rc=$?"
  trk label 1 +x; echo "label rc=$?"
  trk comment 1 /dev/null; echo "comment rc=$?"
  WT=$PWD; BRANCH=regent/1-x; push_branch; echo "push rc=$?"
  worktree_for 1-x; echo "worktree rc=$?"
  step_run 1 1-x; echo "step rc=$?"
  limits_record 1 propose 1 s; echo "record rc=$?"
  limits_hit; echo "hit rc=$?"
  (AP_SHADOW=0) 2>/dev/null; echo "still shadow: $AP_SHADOW"' _ "$AP" 2>&1)
expect_has "list rc=0"
for v in "label rc=97" "comment rc=97" "push rc=1" "worktree rc=1" "step rc=2" "record rc=1" "hit rc=1" "still shadow: 1"; do expect_has "$v"; done
expect_has "ERROR shadow mode: tracker label refused"
expect_has "ERROR shadow mode: git push origin regent/1-x refused"
expect_eq "$(writes)" 0
[ -e "$T/claude.calls" ] && bad "claude started" || ok
[ -e "$H/limit-until" ] && bad "limit-until written" || ok
grep -q "GUARD tracker label refused" "$SD/shadow.log" && ok || bad "GUARD line not in shadow.log"

# ================================================================== tick --shadow and back to live
name="tick --shadow in a live project: one shadow tick; then a live tick starts from the real state"
fresh "mode = live"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
ap tick --shadow
expect_code 0
expect_has "SHADOW 1 propose"
ap tick --shadow
expect_has "PICK 1 apply"
expect_eq "$(writes)" 0
[ -e "$T/claude.calls" ] && bad "claude started in shadow" || ok
ap tick
expect_not "INFO shadow mode"
expect_has "PICK 1 propose est=4.00 remaining=10.00 size=M"
grep -q '^ARGS -p /regent:propose 1-add-ping' "$T/claude.calls" && ok || bad "live session: $(cat "$T/claude.calls" 2>/dev/null)"
grep -q '^CALL POST https://api.github.com/repos/acme/app/issues/1/labels' "$LOG" && ok || bad "live claim: $(cat "$LOG")"
grep -q " proj PICK 1 propose est=4.00 remaining=10.00 size=M type=feature autonomy=mr max_size=M$" "$H/ticks.log" && ok || bad "PICK line in ticks.log: $(cat "$H/ticks.log" 2>/dev/null)"
grep -q " proj TICK .* picked=1 step=propose" "$H/ticks.log" && ok || bad "TICK line in ticks.log"
grep -q "proj	1	propose	0.5" "$H/ledger.tsv" && ok || bad "real ledger: $(cat "$H/ledger.tsv")"
expect_eq "$(wc -l < "$SD/ledger.tsv" | tr -d ' ')" 2

name="shadow mode with a real worktree: the step comes from disk, the answers are not read, nothing written"
setmode shadow
# back from a person: without regent-working a live tick would read the answers into the worktree
jq '(.issues[] | select(.key == "1") | .labels) |= map(select(. != "regent-working"))' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
rm -f "$T/claude.calls"; : > "$LOG"; rm -rf "$SD"
before=$(snapshot); : > "$T/git.calls"
ap tick
expect_code 0
expect_has "PICK 1 propose"
expect_not "INFO answers from the issue"
expect_eq "$(writes)" 0
[ -e "$T/claude.calls" ] && bad "claude started" || ok
expect_eq "$(git_writes)" 0
expect_eq "$(snapshot)" "$before"

name="kill switch and disabled: shadow ticks stop at the gate too, logged in shadow.log only"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
: > "$H/STOP"
ap tick
expect_code 11
grep -q "TICK 11 " "$SD/shadow.log" && ok || bad "TICK 11 not in shadow.log"
[ -e "$H/ticks.log" ] && bad "ticks.log written" || ok
rm -f "$H/STOP"

name="tick with an unknown option → usage, exit 2"
ap tick --bogus
expect_code 2

# ================================================================== shadow-report
name="shadow-report: per window — steps, MRs, the estimate against both budgets, blocks; totals; --since"
fresh "schedule.window = 22:00-07:00" "budget.five_hour_usd = 6"
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Small"
N1=$((NOW + 37800))                # Mon 22:30
for d in 0 1800 3600; do TNOW=$((N1 + d)) ap tick; done
TNOW=$((N1 + 5400)) ap tick        # 00:00: 2 + 1.5 + 1.5 spent, verify 2 × 1.3 > 1 → blocked
expect_code 12
N2=$((N1 + 86400))                 # Tue 22:30
for d in 0 1800 3600; do TNOW=$((N2 + d)) ap tick; done
expect_has "SKIP 1 shadow: delivered"
TNOW=$((N2 + 3600)) ap shadow-report
expect_code 0
expect_has "shadow report: proj — budgets \$6 per 5 h, \$150 per 7 days"
expect_has "2026-11-16 22:00  ticks 4 · steps 3 (propose 1, apply 2) · est \$5.00"
expect_has "  budgets: peak 5 h \$5.00 of \$6 · 7 days \$5.00 of \$150"
expect_has "  blocked by limits: 1 (no-fit 1)"
expect_has "2026-11-17 22:00  ticks 3 · steps 2 (verify 1, deliver 1) · est \$2.00"
expect_has "  would reach an MR: 1 (1) · draft MR (spec-review): 0"
expect_has "  budgets: peak 5 h \$2.00 of \$6 · 7 days \$7.00 of \$150"
expect_has "total: 2 windows · 7 ticks · 5 steps · est \$7.00 · 1 MR · 0 draft MR · 1 blocked by limits"
ap shadow-report --since 2026-11-17
expect_not "2026-11-16 22:00"
expect_has "total: 1 windows · 3 ticks · 2 steps · est \$2.00 · 1 MR"
ap shadow-report --since 17.11.2026
expect_code 2
expect_has "is not YYYY-MM-DD"

name="shadow-report: the Not simulated line lists the park rules that are on (defaults: all four), then the write profiles"
TNOW=$((N2 + 3600)) ap shadow-report
expect_has "Not simulated: dependencies = park, db_tasks = park, scope = park, security_stage = required, the write profiles — a live night parks where their findings appear; shadow assumes every step succeeds"
[ "$(printf '%s\n' "$out" | tail -n 1 | cut -c1-14)" = "Not simulated:" ] && ok || bad "Not simulated is not the last line"
name="… only the active ones: dependencies = allow, scope = warn, security_stage = conditional"
setconf "dependencies = allow" "scope = warn" "security_stage = conditional"
TNOW=$((N2 + 3600)) ap shadow-report
expect_has "Not simulated: db_tasks = park, the write profiles — a live night"
expect_not "dependencies = park"; expect_not "scope = park"; expect_not "security_stage = required"

name="shadow-reset: the shadow state goes; a report then has nothing; the next shadow tick starts over"
ap shadow-reset
expect_has "INFO shadow state removed"
[ -e "$SD" ] && bad "shadow dir still there" || ok
ap shadow-report
expect_has "INFO no shadow ticks yet"
TNOW=$N1 ap tick
expect_has "PICK 1 propose"

# ================================================================== estimates
name="estimates: per command and size, the estimate at pick time against the actual spend; the suggestion"
fresh "mode = live"
{
  for i in 1 2 3 4 5; do
    echo "2026-11-1${i}T22:00:00 proj PICK $i propose est=4.00 remaining=50.00 size=M"
    echo "2026-11-1${i}T22:10:00 proj TICK 0 phase=window picked=$i step=propose outcome=advanced spent=8.00 remaining=40.00 foreign=0"
  done
  for i in 1 2 3 4; do
    echo "2026-11-1${i}T23:00:00 proj PICK $i verify est=2.00 remaining=50.00 size=S"
    echo "2026-11-1${i}T23:10:00 proj TICK 0 phase=window picked=$i step=verify outcome=advanced spent=5.00 remaining=40.00 foreign=0"
  done
  for i in 1 2 3 4 5; do
    echo "2026-11-1${i}T23:30:00 proj PICK $i apply est=3.00 remaining=50.00 size=M"
    echo "2026-11-1${i}T23:30:00 other PICK 9 apply est=3.00 remaining=50.00 size=M"
    echo "2026-11-1${i}T23:30:00 other TICK 0 phase=window picked=9 step=apply outcome=advanced spent=30.00 remaining=40.00 foreign=0"
    echo "2026-11-1${i}T23:40:00 proj TICK 3 phase=window picked=$i step=apply outcome=retry spent=3.30 remaining=40.00 foreign=0"
  done
  echo "2026-11-16T01:00:00 proj PICK 7 propose est=4.00 remaining=50.00 size=M"
  echo "2026-11-16T01:00:00 proj TICK 12 phase=window picked=7 step=propose outcome=limit spent=0.40 remaining=0.00 foreign=0"
  echo "2026-11-16T02:00:00 proj PICK 8 propose est=4.00 remaining=50.00 size=M"
  echo "2026-11-16T02:00:00 proj TICK 10 phase=window picked=- step=- outcome=- spent=0.00 remaining=50.00 foreign=0"
  echo "2026-11-16T03:00:00 proj PICK 6 deliver est=0.00 remaining=50.00 size=M"
  echo "2026-11-16T03:00:00 proj TICK 0 phase=window picked=6 step=deliver outcome=deliver spent=0.00 remaining=50.00 foreign=0"
} > "$H/ticks.log"
ap estimates
expect_code 0
expect_has "command  size model      samples"
printf '%s\n' "$out" | grep -qE '^propose +M +default +5 +4\.00 +8\.00 +2\.00$' && ok || bad "propose row"
printf '%s\n' "$out" | grep -qE '^verify +S +default +4 +2\.00 +5\.00 +2\.50$' && ok || bad "verify row"
printf '%s\n' "$out" | grep -qE '^apply +M +default +5 +3\.00 +3\.30 +1\.10$' && ok || bad "apply row (another project's ticks left out)"
expect_has "SUGGEST propose M: ratio 2.00 outside 0.7-1.5 over 5 samples — default \$4.00 → \$8.00 — set estimate.propose.M = 8.00 in ai/autopilot.conf"
expect_not "SUGGEST verify"
expect_not "SUGGEST apply"
expect_eq "$(printf '%s\n' "$out" | grep -c '^propose')" 1

name="estimates: a ratio below 0.7 suggests a lower default; no ticks → a note"
{ for i in 1 2 3 4 5; do
    echo "2026-11-1${i}T23:30:00 proj PICK $i apply est=3.00 remaining=50.00 size=L"
    echo "2026-11-1${i}T23:40:00 proj TICK 0 phase=window picked=$i step=apply outcome=advanced spent=1.50 remaining=40.00 foreign=0"
  done; } > "$H/ticks.log"
ap estimates
expect_has "SUGGEST apply L: ratio 0.50 outside 0.7-1.5 over 5 samples — default \$1.50 per task → \$0.75 — set estimate.apply.L = 0.75 in ai/autopilot.conf"
rm -f "$H/ticks.log"
ap estimates
expect_has "INFO no ticks yet"

name="estimates by model (E15): two models for apply S → two rows; SUGGEST only from the routed model's samples"
{ for i in 1 2 3 4 5; do
    echo "2026-11-1${i}T23:30:00 proj PICK $i apply est=1.50 remaining=50.00 size=S type=feature autonomy=mr max_size=M"
    echo "2026-11-1${i}T23:40:00 proj TICK 0 phase=window picked=$i step=apply outcome=advanced spent=3.00 remaining=40.00 foreign=0"
    echo "2026-11-1${i}T23:50:00 proj PICK $i apply est=1.50 remaining=50.00 size=S type=feature autonomy=mr max_size=M model=sonnet"
    echo "2026-11-1${i}T23:55:00 proj TICK 0 phase=window picked=$i step=apply outcome=advanced spent=0.60 remaining=40.00 foreign=0"
  done; } > "$H/ticks.log"
ap estimates
expect_code 0
printf '%s\n' "$out" | grep -qE '^apply +S +default +5 +1\.50 +3\.00 +2\.00$' && ok || bad "the default model's row"
printf '%s\n' "$out" | grep -qE '^apply +S +sonnet +5 +1\.50 +0\.60 +0\.40$' && ok || bad "the sonnet row"
# no route: the default model's samples decide
expect_has "SUGGEST apply S: ratio 2.00 outside"
expect_not "ratio 0.40"
printf 'model.S = sonnet\n' >> "$P/ai/autopilot.conf"
ap estimates
# the route gives apply S sonnet: only its samples suggest, the old model's runs do not set the key
expect_has "SUGGEST apply S: ratio 0.40 outside 0.7-1.5 over 5 samples — default \$1.50 per task → \$0.60 — set estimate.apply.S = 0.60 in ai/autopilot.conf"
expect_not "ratio 2.00"
printf 'model.apply = opus\n' >> "$P/ai/autopilot.conf"
ap estimates
# the step key wins: the route is opus now, no samples of it → no SUGGEST
expect_not "SUGGEST"

name="estimate.* keys: the fallback estimates of the PICK lines"
fresh "estimate.propose.M = 6.00" "estimate.apply.M = 2.25"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
ap tick
expect_has "PICK 1 propose est=6.00 remaining=100.00 size=M"
ap tick
expect_has "PICK 1 apply est=2.25 remaining=94.00 tasks=1 size=M"

name="estimate.* keys: the SUGGEST line starts from the configured default and names its key"
fresh "mode = live" "estimate.propose.M = 5.00"
{ for i in 1 2 3 4 5; do
    echo "2026-11-1${i}T22:00:00 proj PICK $i propose est=4.00 remaining=50.00 size=M"
    echo "2026-11-1${i}T22:10:00 proj TICK 0 phase=window picked=$i step=propose outcome=advanced spent=8.00 remaining=40.00 foreign=0"
  done; } > "$H/ticks.log"
ap estimates
expect_has "SUGGEST propose M: ratio 2.00 outside 0.7-1.5 over 5 samples — default \$5.00 → \$10.00 — set estimate.propose.M = 10.00 in ai/autopilot.conf"
fresh "mode = live" "estimate.propose.M = abc"
ap estimates
expect_code 2

name="config: mode accepts live | shadow only; status shows it"
fresh "mode = dry"
ap status
expect_code 2
expect_has "mode: 'dry' is not one of live | shadow"
fresh
ap status
expect_has "mode: shadow"


# ================================================================== the expiring window (limits.expire, E14)
# xsnap <five_hour used> <seconds to its reset>: a fresh snapshot written elsewhere (shadow mode runs no probe)
xsnap() {
  printf '{"written":%s,"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":10,"resets_at":%s}}\n' \
    "$((NOW - 60))" "$1" "$((NOW + $2))" "$((NOW + 86400))" > "$S/limits.json"
}
name="shadow, step at 90 %: the pick carries expire=step, the marker lands in the shadow dir, not in the home"
fresh "limits.expire = step"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
xsnap 90 1200
ap tick
expect_code 0
expect_has "PICK 1 propose est=4.00 remaining=100.00 size=M type=feature autonomy=mr max_size=M expire=step"
expect_has "INFO expire: the extra step past the five-hour stop, for the reset at 2026-11-16 12:20 ($SD/expire.used)"
expect_eq "$(cut -f1 "$SD/expire.used" 2>/dev/null)" "$((NOW + 1200))"
[ -e "$H/expire.used" ] && bad "the real marker was written in shadow mode" || ok
grep -q 'expire=step' "$SD/shadow.log" && ok || bad "the shadow log's PICK line has no expire=step"
name="… the next shadow tick of the same reset: the allowance is used — exit 12, BLOCK five-hour"
ap tick
expect_code 12
expect_has "INFO limits: five-hour"
grep -q "BLOCK five-hour remaining=0.00" "$SD/shadow.log" && ok || bad "BLOCK line: $(cat "$SD/shadow.log")"
name="… a fit pick in the same window: 10 % used → expire=fit"
xsnap 10 1200
ap tick
expect_code 0
expect_has "expire=fit"
name="… shadow-report counts the expiring picks per window"
ap shadow-report
expect_code 0
expect_has "  expiring: 2 picks (fit 1, step 1)"
name="shadow-report: no expiring line with limits.expire = off and no expire= pick"
fresh
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
xsnap 10 1200
ap tick
expect_not "expire="
ap shadow-report
expect_not "expiring:"
name="shadow: a snapshot the probe would have refreshed (400 s old) never opens the window — no probe in shadow mode"
fresh "limits.expire = fit"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s},"seven_day":{"used_percentage":10,"resets_at":%s}}\n' \
  "$((NOW - 400))" "$((NOW + 1200))" "$((NOW + 86400))" > "$S/limits.json"
ap tick
expect_code 0
expect_not "expire="
[ -e "$T/claude.calls" ] && bad "a probe ran in shadow mode" || ok
ap shadow-report
expect_has "  expiring: 0 picks (fit 0, step 0)"

# ================================================================== the expiring weekly window (limits.weekly_expire)
name="shadow, weekly step at 90 %: PICK … weekly_expire=step, counted by shadow-report apart from expiring:"
fresh "limits.weekly_expire = step"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s},"seven_day":{"used_percentage":90,"resets_at":%s}}\n' \
  "$((NOW - 60))" "$((NOW + 10800))" "$((NOW + 3600))" > "$S/limits.json"
ap tick
expect_code 0
expect_has "max_size=M weekly_expire=step"
ap shadow-report
expect_has "  expiring week: 1 picks (fit 0, step 1)"
expect_not "  expiring: "

name="the token never reaches the output"
grep -rqF tok-SECRET "$T"/s*/curl.log "$T"/s*/aphome 2>/dev/null && bad "token in a log" || ok

echo "autopilot-shadow.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
