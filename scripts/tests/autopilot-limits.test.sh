#!/usr/bin/env bash
# Tests for scripts/autopilot/limits.sh (snapshot, ledger, limit-until, the probe) and the limits part of
# scripts/autopilot.sh (`limits`, tick exit 12) — a fixture project in a temp directory, a fake `claude` first on
# PATH, no network.
# Usage: bash scripts/tests/autopilot-limits.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
CONFIG="$HERE/../autopilot/config.sh"
LIMITS="$HERE/../autopilot/limits.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-limits-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
P="$T/proj"
H="$T/aphome"
LF="$T/limits.json"
LEDGER="$H/ledger.tsv"
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-limits.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

# every time is UTC; Monday 2026-11-16 00:00 UTC
export TZ=UTC
MON=1794787200
NOW=$(( MON + 23 * 3600 ))        # Mon 23:00 — inside 22:00-07:00
NOON=$(( MON + 12 * 3600 ))       # Mon 12:00 — outside it

mkdir -p "$P/ai/docs" "$T/bin" "$T/userhome"
echo "# Architecture" > "$P/ai/docs/architecture.md"

# fake claude: logs its arguments and the secret variables it sees, prints $T/stream.jsonl, exits $T/claude.exit
cat > "$T/bin/claude" <<EOF
#!/bin/sh
echo "ARGS \$*" >> "$T/claude.calls"
echo "ENV api=\${ANTHROPIC_API_KEY:-unset} tracker=\${REGENT_TRACKER_TOKEN:-unset} trello=\${REGENT_TRELLO_KEY:-unset} jira=\${REGENT_JIRA_EMAIL:-unset}" >> "$T/claude.calls"
[ -n "\${FAKE_HANG:-}" ] && . "\$FAKE_HANG"
[ -f "$T/stream.jsonl" ] && cat "$T/stream.jsonl"
exit \$(cat "$T/claude.exit" 2>/dev/null || echo 0)
EOF
chmod +x "$T/bin/claude"
# fake curl: an empty tracker (every call answers [] with HTTP 200), each call logged — a tick that passes the
# limits finds nothing runnable
cat > "$T/bin/curl" <<EOF
#!/bin/bash
out=/dev/stdout; w=""; m=GET
while [ \$# -gt 0 ]; do case "\$1" in -o) out=\$2; shift ;; -w) w=\$2; shift ;; -X) m=\$2; shift ;; esac; shift; done
echo "CURL \$m \$(grep '^url' | head -n 1)" >> "$T/curl.calls"
echo '[]' > "\$out"; [ -n "\$w" ] && printf 200
exit 0
EOF
chmod +x "$T/bin/curl"

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$out" = "$1" ] && ok || bad "expected '$1'"; }
expect_nofile() { [ -e "$1" ] && bad "unexpected file $1" || ok; }
expect_file()   { [ -e "$1" ] && ok || bad "missing file $1"; }

conf() { printf '%s\n' "enabled = true" "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" "$@" > "$P/ai/autopilot.conf"; }
conf

# lim <now> <phase> <shell code>: config.sh + limits.sh sourced in the project, then the code
lim() {
  local now=$1 phase=$2; shift 2
  out=$(cd "$P" && env -u ANTHROPIC_API_KEY HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" \
    REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$now" AUTOPILOT_PHASE="$phase" \
    "$BASH" -c '. "$1"; . "$2"; config_load || exit 2; eval "$3"' _ "$CONFIG" "$LIMITS" "$*" 2>&1)
  code=$?
}
# run <now> <command…>: autopilot.sh in the project
run() {
  local now=$1; shift
  out=$(cd "$P" && env -u ANTHROPIC_API_KEY HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_TRACKER_TOKEN=tracker-secret \
    REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_ENV="$T/none.env" \
    REGENT_AUTOPILOT_NOW="$now" "$BASH" "$AP" "$@" 2>&1)
  code=$?
}
# remaining <now> <phase>: "<usd> <reason> <until>"
remaining() { lim "$1" "$2" 'limits_check; echo "$LIMITS_REMAINING $LIMITS_REASON ${LIMITS_UNTIL:--}"'; }
# snapshot <written> <fh used> <fh resets> <sd used> <sd resets>  ("-" leaves a window out)
snapshot() {
  local fh="" sd=""
  [ "$2" = - ] || fh=",\"five_hour\":{\"used_percentage\":$2,\"resets_at\":$3}"
  [ "$4" = - ] || sd=",\"seven_day\":{\"used_percentage\":$4,\"resets_at\":$5}"
  printf '{"written":%s%s%s}\n' "$1" "$fh" "$sd" > "$LF"
}
reset_state() { rm -rf "$H" "$LF" "$T/claude.calls" "$T/stream.jsonl" "$T/claude.exit"; mkdir -p "$H"; }
ledger() { printf '%s\tproj\tT-1\tapply\t%s\tsess\n' "$1" "$2" >> "$LEDGER"; }
event() { printf '{"type":"rate_limit_event","rate_limit_info":{"status":"%s","unifiedWindows":%s}}\n' "$1" "$2"; }
result() { printf '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":%s,"session_id":"%s"}\n' "$1" "$2"; }

FH_RESET=$(( NOW + 3600 )); SD_RESET=$(( NOW + 86400 ))

# --- snapshot --------------------------------------------------------------------------------------------
name="no snapshot, no ledger → the five-hour budget"
reset_state; remaining "$NOW" window; expect_eq "15.00 ok -"

name="fresh snapshot below both stops → the ledger decides"
snapshot $((NOW - 60)) 50 "$FH_RESET" 10 "$SD_RESET"
remaining "$NOW" window; expect_eq "15.00 ok -"

name="stale snapshot ignored (written before limits.snapshot_max_age)"
snapshot $((NOW - 901)) 99 "$FH_RESET" 99 "$SD_RESET"
remaining "$NOW" window; expect_eq "15.00 ok -"
snapshot $((NOW - 900)) 99 "$FH_RESET" 10 "$SD_RESET"
remaining "$NOW" window; expect_eq "0.00 five-hour $FH_RESET"

name="a window whose resets_at passed is ignored"
snapshot $((NOW - 60)) 99 "$NOW" 99 $((NOW - 1))
remaining "$NOW" window; expect_eq "15.00 ok -"

name="five-hour stop inside the window: 85 blocks, 84.9 does not"
snapshot $((NOW - 60)) 85 "$FH_RESET" 10 "$SD_RESET"
remaining "$NOW" window; expect_eq "0.00 five-hour $FH_RESET"
snapshot $((NOW - 60)) 84.9 "$FH_RESET" 10 "$SD_RESET"
remaining "$NOW" window; expect_eq "15.00 ok -"

name="five-hour stop outside the window: 40 blocks, 39 does not"
snapshot $((NOW - 60)) 40 "$FH_RESET" 10 "$SD_RESET"
remaining "$NOW" outside; expect_eq "0.00 five-hour $FH_RESET"
snapshot $((NOW - 60)) 39 "$FH_RESET" 10 "$SD_RESET"
remaining "$NOW" outside; expect_eq "15.00 ok -"

name="weekly stop in both phases: 80 blocks, 79 does not"
snapshot $((NOW - 60)) 10 "$FH_RESET" 80 "$SD_RESET"
remaining "$NOW" window; expect_eq "0.00 weekly $SD_RESET"
remaining "$NOW" outside; expect_eq "0.00 weekly $SD_RESET"
snapshot $((NOW - 60)) 10 "$FH_RESET" 79 "$SD_RESET"
remaining "$NOW" window; expect_eq "15.00 ok -"
remaining "$NOW" outside; expect_eq "15.00 ok -"

name="configured stops are used"
conf "limits.five_hour_stop = 50" "limits.weekly_stop = 30"
snapshot $((NOW - 60)) 50 "$FH_RESET" 10 "$SD_RESET"
remaining "$NOW" window; expect_eq "0.00 five-hour $FH_RESET"
snapshot $((NOW - 60)) 10 "$FH_RESET" 30 "$SD_RESET"
remaining "$NOW" window; expect_eq "0.00 weekly $SD_RESET"
conf

name="one window absent: the other still decides"
snapshot $((NOW - 60)) - - 90 "$SD_RESET"
remaining "$NOW" window; expect_eq "0.00 weekly $SD_RESET"

# --- ledger ----------------------------------------------------------------------------------------------
name="ledger: the 5 h edge (17999 s old counts, 18000 s does not)"
reset_state
ledger $((NOW - 17999)) 4.5
ledger $((NOW - 18000)) 3
remaining "$NOW" window; expect_eq "10.50 ok -"

name="ledger: the 7 day edge (604799 s old counts, 604800 s does not)"
reset_state; conf "budget.weekly_usd = 20"
ledger $((NOW - 604799)) 7.25
ledger $((NOW - 604800)) 100
ledger $((NOW - 3600)) 1.25
remaining "$NOW" window; expect_eq "11.50 ok -"

name="ledger: five-hour budget spent → 0, budget-5h, until the oldest spend leaves the 5 h"
reset_state; conf
ledger $((NOW - 7200)) 10
ledger $((NOW - 3600)) 6
remaining "$NOW" window; expect_eq "0.00 budget-5h $((NOW - 7200 + 18000))"

name="ledger: weekly budget spent → 0, budget-week"
reset_state; conf "budget.weekly_usd = 20"
ledger $((NOW - 200000)) 12
ledger $((NOW - 100000)) 9
remaining "$NOW" window; expect_eq "0.00 budget-week $((NOW - 200000 + 604800))"
conf

name="ledger: two decimals, never below 0, out-of-order lines"
reset_state
ledger $((NOW - 60)) 0.333
ledger $((NOW - 7200)) 0.0006
remaining "$NOW" window; expect_eq "14.67 ok -"

name="limits_record appends epoch, project, key, step, cost, session, tick (REGENT_AUTOPILOT_TICK, else -)"
reset_state
lim "$NOW" window 'limits_record T-7 propose 1.2345 sess-1; REGENT_AUTOPILOT_TICK=123-45 limits_record T-7 verify oops sess-2; REGENT_AUTOPILOT_TICK="a	b" limits_record T-8 apply 1 s3'
expect_code 0
out=$(cat "$LEDGER")
expect_eq "$(printf '%s\tproj\tT-7\tpropose\t1.234500\tsess-1\t-\n%s\tproj\tT-7\tverify\t0.000000\tsess-2\t123-45\n%s\tproj\tT-8\tapply\t1.000000\ts3\t-' "$NOW" "$NOW" "$NOW")"

# --- limit-until -----------------------------------------------------------------------------------------
name="limit-until in the future → 0, limit-hit; in the past → ignored"
reset_state
echo $((NOW + 600)) > "$H/limit-until"
remaining "$NOW" window; expect_eq "0.00 limit-hit $((NOW + 600))"
echo $((NOW - 1)) > "$H/limit-until"
remaining "$NOW" window; expect_eq "15.00 ok -"

name="limits_hit without a snapshot → now + 1800"
reset_state
lim "$NOW" window 'limits_hit'; out=$(cat "$H/limit-until"); expect_eq "$((NOW + 1800))"

name="limits_hit with a snapshot → its five_hour.resets_at"
snapshot $((NOW - 5000)) 99 "$FH_RESET" 10 "$SD_RESET"
lim "$NOW" window 'limits_hit'; out=$(cat "$H/limit-until"); expect_eq "$FH_RESET"

name="limits_hit with a passed resets_at → now + 1800"
snapshot $((NOW - 60)) 99 $((NOW - 1)) 10 "$SD_RESET"
lim "$NOW" window 'limits_hit'; out=$(cat "$H/limit-until"); expect_eq "$((NOW + 1800))"

# --- limits_snapshot_from_stream -------------------------------------------------------------------------
name="from stream: the last rate_limit_event wins; utilization × 100, resetsAt"
reset_state
{
  echo '{"type":"system","subtype":"init"}'
  event allowed '{"five_hour":{"utilization":0.1,"resetsAt":1794900000,"status":"allowed"},"seven_day":{"utilization":0.02,"resetsAt":1794990000,"status":"allowed"}}'
  echo 'not json at all'
  event allowed '{"five_hour":{"utilization":0.29,"resetsAt":1794918600,"status":"allowed"},"seven_day":{"utilization":0.05,"resetsAt":1794996000,"status":"allowed"}}'
  result 0.01 s1
} > "$T/s.jsonl"
lim "$NOW" window "limits_snapshot_from_stream '$T/s.jsonl'"; expect_code 0
out=$(jq -c . "$LF")
expect_eq "{\"written\":$NOW,\"five_hour\":{\"used_percentage\":29,\"resets_at\":1794918600},\"seven_day\":{\"used_percentage\":5,\"resets_at\":1794996000}}"
if ls "$T"/limits.json.tmp.* >/dev/null 2>&1; then bad "temp file left"; else ok; fi

name="from stream: one window missing → absent from the file"
event allowed '{"seven_day":{"utilization":0.5,"resetsAt":1794996000}}' > "$T/s.jsonl"
lim "$NOW" window "limits_snapshot_from_stream '$T/s.jsonl'"
out=$(jq -c '[has("five_hour"), .seven_day.used_percentage]' "$LF"); expect_eq "[false,50]"

name="from stream: no event → the file is left as it is"
cp "$LF" "$T/before.json"
result 0.01 s1 > "$T/s.jsonl"
lim "$NOW" window "limits_snapshot_from_stream '$T/s.jsonl'"; expect_code 0
cmp -s "$LF" "$T/before.json" && ok || bad "limits.json changed"
lim "$NOW" window "limits_snapshot_from_stream '$T/missing.jsonl'"; expect_code 0
cmp -s "$LF" "$T/before.json" && ok || bad "limits.json changed by a missing file"

# --- limits_probe ----------------------------------------------------------------------------------------
STREAM_OK() {
  {
    echo '{"type":"system","subtype":"init"}'
    event allowed '{"five_hour":{"utilization":0.3,"resetsAt":'"$FH_RESET"'},"seven_day":{"utilization":0.1,"resetsAt":'"$SD_RESET"'}}'
    result 0.0006 probe-sess
  } > "$T/stream.jsonl"
}

name="probe: fresh snapshot → claude not called"
reset_state; STREAM_OK
snapshot $((NOW - 60)) 10 "$FH_RESET" 10 "$SD_RESET"
lim "$NOW" window 'limits_probe'; expect_code 0
[ -e "$T/claude.calls" ] && bad "claude was called" || ok
[ -e "$LEDGER" ] && bad "ledger written" || ok

name="probe: stale snapshot → called with the probe flags and no secrets; snapshot and ledger written"
snapshot $((NOW - 1000)) 10 "$FH_RESET" 10 "$SD_RESET"
out=$(cd "$P" && HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" \
  REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" ANTHROPIC_API_KEY=sk-x REGENT_TRACKER_TOKEN=tok \
  REGENT_TRELLO_KEY=key REGENT_JIRA_EMAIL=bot@example.com "$BASH" -c '. "$1"; . "$2"; config_load; limits_probe' _ "$CONFIG" "$LIMITS" 2>&1); code=$?
expect_code 0
expect_has "INFO probe: snapshot refreshed"
calls=$(cat "$T/claude.calls" 2>/dev/null)
case "$calls" in *'ARGS -p Reply: ok --model haiku --output-format stream-json --verbose --max-turns 1 --tools  --setting-sources '*) ok ;;
  *) bad "probe arguments: $calls" ;; esac
case "$calls" in *'ENV api=unset tracker=unset trello=unset jira=unset'*) ok ;; *) bad "secrets reached claude: $calls" ;; esac
out=$(jq -c '[.written, .five_hour.used_percentage, .seven_day.used_percentage]' "$LF"); expect_eq "[$NOW,30,10]"
out=$(cat "$LEDGER"); expect_eq "$(printf '%s\tproj\t-\tprobe\t0.000600\tprobe-sess\t-' "$NOW")"

name="probe: no snapshot at all → called"
reset_state; STREAM_OK
lim "$NOW" window 'limits_probe'
[ -s "$T/claude.calls" ] && ok || bad "claude not called"
[ -f "$LF" ] && ok || bad "no snapshot written"

name="probe: limit-until in the future → not called"
reset_state; STREAM_OK
echo $((NOW + 600)) > "$H/limit-until"
lim "$NOW" window 'limits_probe'
[ -e "$T/claude.calls" ] && bad "claude was called" || ok

name="probe: a failing fake → no error, no ledger line, the ledger decides"
reset_state; echo 1 > "$T/claude.exit"
ledger $((NOW - 60)) 5
lim "$NOW" window 'limits_probe; echo "rc=$?"; limits_remaining_usd'
expect_code 0
expect_has "rc=0"
expect_has "INFO probe failed"
expect_has "10.00"
[ "$(wc -l < "$LEDGER" | tr -d ' ')" = 1 ] && ok || bad "a ledger line added for a failed probe"
[ -e "$LF" ] && bad "a snapshot written by a failed probe" || ok

name="probe: a hanging claude is killed after REGENT_AUTOPILOT_PROBE_TIMEOUT"
reset_state; echo 'exec sleep 30' > "$T/hang"
start=$(date +%s)
out=$(cd "$P" && HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" \
  REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_PROBE_TIMEOUT=1 FAKE_HANG="$T/hang" \
  "$BASH" -c '. "$1"; . "$2"; config_load; limits_probe' _ "$CONFIG" "$LIMITS" 2>&1); code=$?
expect_code 0
expect_has "INFO probe failed"
[ $(( $(date +%s) - start )) -lt 10 ] && ok || bad "the probe was not killed"

# --- the window a limit hit: limits_hit [window], limits_hit_window, the probe's stop -----------------------
# tevent <status> <rateLimitType> <unifiedWindows json>
tevent() { printf '{"type":"rate_limit_event","rate_limit_info":{"status":"%s","rateLimitType":"%s","unifiedWindows":%s}}\n' "$1" "$2" "$3"; }
WINS_SD_REJ='{"five_hour":{"utilization":0.4,"resetsAt":'"$FH_RESET"',"status":"allowed"},"seven_day":{"utilization":1.0,"resetsAt":'"$SD_RESET"',"status":"rejected"}}'
WINS_FH_REJ='{"five_hour":{"utilization":1.0,"resetsAt":'"$FH_RESET"',"status":"rejected"},"seven_day":{"utilization":0.3,"resetsAt":'"$SD_RESET"',"status":"allowed"}}'

name="probe: status rejected, rateLimitType seven_day → limit-until = the seven_day reset, INFO line"
reset_state
{ echo '{"type":"system","subtype":"init"}'; tevent rejected seven_day "$WINS_SD_REJ"; result 0.0006 probe-sess; } > "$T/stream.jsonl"
lim "$NOW" window 'limits_probe; limits_check; echo "$LIMITS_REMAINING $LIMITS_REASON $LIMITS_UNTIL"'
expect_code 0
expect_has "INFO probe: rate limit rejected (seven_day) — no step until 2026-11-17 23:00"
expect_has "0.00 limit-hit $SD_RESET"
out=$(cat "$H/limit-until"); expect_eq "$SD_RESET"
out=$(cut -f4 "$LEDGER"); expect_eq probe

name="probe: status rejected, rateLimitType five_hour → limit-until = the five_hour reset"
reset_state
{ tevent rejected five_hour "$WINS_FH_REJ"; result 0.0006 probe-sess; } > "$T/stream.jsonl"
lim "$NOW" window 'limits_probe'
expect_has "INFO probe: rate limit rejected (five_hour) — no step until 2026-11-17 00:00"
out=$(cat "$H/limit-until"); expect_eq "$FH_RESET"

name="probe: allowed_warning is no stop"
reset_state
{ tevent allowed_warning five_hour "$WINS_FH_REJ"; result 0.0006 probe-sess; } > "$T/stream.jsonl"
lim "$NOW" window 'limits_probe'
expect_not "INFO probe: rate limit"
expect_nofile "$H/limit-until"

name="limits_hit seven_day: the snapshot's seven_day reset; without one now + 21600; five_hour as before"
reset_state
snapshot $((NOW - 60)) 99 "$FH_RESET" 100 "$SD_RESET"
lim "$NOW" window 'limits_hit seven_day'; out=$(cat "$H/limit-until"); expect_eq "$SD_RESET"
lim "$NOW" window 'limits_hit five_hour'; out=$(cat "$H/limit-until"); expect_eq "$FH_RESET"
snapshot $((NOW - 60)) 99 "$FH_RESET" - -
lim "$NOW" window 'limits_hit seven_day'; out=$(cat "$H/limit-until"); expect_eq "$((NOW + 21600))"
snapshot $((NOW - 60)) 99 "$FH_RESET" 100 $((NOW - 1))
lim "$NOW" window 'limits_hit seven_day'; out=$(cat "$H/limit-until"); expect_eq "$((NOW + 21600))"
rm -f "$LF"
lim "$NOW" window 'limits_hit seven_day'; out=$(cat "$H/limit-until"); expect_eq "$((NOW + 21600))"

name="limits_hit_window: the rateLimitType of the last rejected event"
{ tevent rejected five_hour "$WINS_FH_REJ"; tevent allowed five_hour '{}'; tevent rejected seven_day_opus '{}'; } > "$T/w.jsonl"
lim "$NOW" window "limits_hit_window '$T/w.jsonl'"; expect_eq seven_day
{ tevent rejected seven_day '{}'; tevent rejected five_hour '{}'; } > "$T/w.jsonl"
lim "$NOW" window "limits_hit_window '$T/w.jsonl'"; expect_eq five_hour

name="limits_hit_window: no usable type → a rejected unifiedWindows entry"
{ tevent rejected overage "$WINS_SD_REJ"; } > "$T/w.jsonl"
lim "$NOW" window "limits_hit_window '$T/w.jsonl'"; expect_eq seven_day
{ event allowed "$WINS_FH_REJ"; } > "$T/w.jsonl"
lim "$NOW" window "limits_hit_window '$T/w.jsonl'"; expect_eq five_hour

name="limits_hit_window: 'weekly limit' in the log or the result text → seven_day"
{ event allowed '{}'; result 0.1 s1; } > "$T/w.jsonl"
echo "Claude AI weekly limit reached · resets Mon" > "$T/w.log"
lim "$NOW" window "limits_hit_window '$T/w.jsonl' '$T/w.log'"; expect_eq seven_day
: > "$T/w.log"
{ event allowed '{}'; printf '{"type":"result","subtype":"success","is_error":true,"result":"You hit your Weekly limit","total_cost_usd":0}\n'; } > "$T/w.jsonl"
lim "$NOW" window "limits_hit_window '$T/w.jsonl' '$T/w.log'"; expect_eq seven_day

name="limits_hit_window: nothing names a window → five_hour"
{ event allowed '{}'; result 0.1 s1; } > "$T/w.jsonl"
echo "You have hit your session limit" > "$T/w.log"
lim "$NOW" window "limits_hit_window '$T/w.jsonl' '$T/w.log'"; expect_eq five_hour
lim "$NOW" window "limits_hit_window '$T/missing.jsonl'"; expect_eq five_hour

# --- the ledger's pruning (limits_prune) and its readers ---------------------------------------------------
DAY=86400
STEP="$HERE/../autopilot/step.sh"
# lims <now> <shell code>: as lim, with step.sh sourced too (_task_spent)
lims() {
  local now=$1; shift
  out=$(cd "$P" && env HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$now" HERE="$HERE/.." \
    "$BASH" -c '. "$1"; . "$2"; . "$3"; config_load || exit 2; eval "$4"' _ "$CONFIG" "$LIMITS" "$STEP" "$*" 2>&1)
  code=$?
}
# lline <epoch> <project> <key> <step> <usd>: a 7-column line; lline6: an older 6-column one
lline()  { printf '%s\t%s\t%s\t%s\t%s\tsess\t1-1\n' "$@" >> "$LEDGER"; }
lline6() { printf '%s\t%s\t%s\t%s\t%s\tsess\n' "$@" >> "$LEDGER"; }
SPENT='for k in T-1 T-2 T-3; do printf "%s=%s " "$k" "$(_task_spent "$k")"; done; limits_check; echo "rem=$LIMITS_REMAINING"'
prune_fixture() {
  reset_state; conf
  lline  $((NOW - 50 * DAY)) proj T-1 verify 2.00
  lline  $((NOW - 45 * DAY)) proj T-1 apply 0.75
  lline6 $((NOW - 40 * DAY)) proj T-1 apply 1.25
  lline  $((NOW - 40 * DAY)) other T-1 apply 3
  lline  $((NOW - 36 * DAY)) proj T-2 propose 4
  echo "not a ledger line" >> "$LEDGER"
  lline  $((NOW - 10 * DAY)) proj T-1 apply 1.5
  lline6 $((NOW - 3600)) proj T-2 verify 0.5
  lline  $((NOW - 60)) proj T-3 apply 0.125
}

name="prune: lines younger than the keep days stay as they are, older ones collapse per project and key"
prune_fixture
lims "$NOW" "$SPENT"; before=$out
expect_eq "T-1=5.50 T-2=4.50 T-3=0.12 rem=14.38"
lims "$NOW" 'limits_prune'; expect_code 0
expect_has "INFO ledger pruned: 5 line(s) older than 35 days collapsed into 3 (one per project and key)"
out=$(LC_ALL=C sort "$LEDGER")
expect_eq "$(printf '%s\n' "$(printf '%s\tproj\tT-1\tapply\t1.5\tsess\t1-1' $((NOW - 10 * DAY)))" \
  "$(printf '%s\tother\tT-1\tpruned\t3.000000\t-\t-' $((NOW - 40 * DAY)))" \
  "$(printf '%s\tproj\tT-1\tpruned\t4.000000\t-\t-' $((NOW - 40 * DAY)))" \
  "$(printf '%s\tproj\tT-2\tpruned\t4.000000\t-\t-' $((NOW - 36 * DAY)))" \
  "$(printf '%s\tproj\tT-2\tverify\t0.5\tsess' $((NOW - 3600)))" \
  "$(printf '%s\tproj\tT-3\tapply\t0.125\tsess\t1-1' $((NOW - 60)))" \
  "not a ledger line" | LC_ALL=C sort)"

name="prune: _task_spent and the window sums equal before and after; no .pruning, the marker holds the day"
lims "$NOW" "$SPENT"; expect_eq "$before"
expect_nofile "$LEDGER.pruning"; expect_nofile "$H/ledger.prune.lock"
out=$(cat "$H/ledger.pruned"); expect_eq "2026-11-16"

name="prune: once a day — a second run the same day leaves the ledger alone; the next day prunes again"
lline $((NOW - 60 * DAY)) proj T-2 apply 1
cp "$LEDGER" "$T/ledger.before"
lims "$NOW" 'limits_prune'; expect_eq ""
cmp -s "$LEDGER" "$T/ledger.before" && ok || bad "the ledger changed on a second run the same day"
lims $((NOW + DAY)) 'limits_prune'
expect_has "INFO ledger pruned: 4 line(s) older than 35 days collapsed into 3"
out=$(grep -c "proj	T-2	pruned	5.000000" "$LEDGER"); expect_eq 1
out=$(cat "$H/ledger.pruned"); expect_eq "2026-11-17"

name="prune: nothing older than the keep days → no rewrite, the marker written"
reset_state
lline $((NOW - 3600)) proj T-1 apply 1
cp "$LEDGER" "$T/ledger.before"
lims "$NOW" 'limits_prune'; expect_eq ""
cmp -s "$LEDGER" "$T/ledger.before" && ok || bad "the ledger was rewritten"
expect_file "$H/ledger.pruned"

name="prune: REGENT_AUTOPILOT_LEDGER_KEEP_DAYS — 10 keeps 10 days; below 8 counts as 8"
reset_state
lline $((NOW - 9 * DAY)) proj T-1 apply 1
lline $((NOW - 11 * DAY)) proj T-1 apply 2
lims "$NOW" 'REGENT_AUTOPILOT_LEDGER_KEEP_DAYS=10 limits_prune'
expect_has "1 line(s) older than 10 days"
reset_state
lline $((NOW - 7 * DAY - 60)) proj T-1 apply 1
lline $((NOW - 9 * DAY)) proj T-1 apply 2
lims "$NOW" 'REGENT_AUTOPILOT_LEDGER_KEEP_DAYS=3 limits_prune'
expect_has "1 line(s) older than 8 days collapsed into 1"
out=$(grep -c "	pruned	" "$LEDGER"); expect_eq 1

name="prune: skipped while the prune lock is held; a lock older than an hour is taken over"
prune_fixture
mkdir "$H/ledger.prune.lock"
cp "$LEDGER" "$T/ledger.before"
lims "$NOW" 'limits_prune'
expect_has "INFO ledger prune skipped: $H/ledger.prune.lock is held"
cmp -s "$LEDGER" "$T/ledger.before" && ok || bad "the ledger changed under a held lock"
expect_nofile "$H/ledger.pruned"
touch -t 202001010000 "$H/ledger.prune.lock"
lims "$NOW" 'limits_prune'
expect_has "INFO ledger pruned: 5 line(s)"
expect_nofile "$H/ledger.prune.lock"

name="prune: an append between the rename and the rewrite survives"
prune_fixture
lims "$NOW" "$SPENT"; before=$out
( cd "$P" && env HOME="$T/userhome" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_ENV="$T/none.env" \
    REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '. "$1"; . "$2"; config_load; limits_prune' _ "$CONFIG" "$LIMITS" > "$T/prune.out" 2>&1 ) &
pp=$!
n=0; while [ ! -f "$LEDGER.pruning" ] && [ "$n" -lt 100 ]; do sleep 0.05; n=$((n + 1)); done
[ -f "$LEDGER.pruning" ] && ok || bad "no ledger.tsv.pruning seen during the prune"
lims "$NOW" 'limits_record T-3 verify 0.25 late; '"$SPENT"; during=$out
wait "$pp"
out=$(cat "$T/prune.out"); expect_has "INFO ledger pruned: 5 line(s)"
out=$(grep -c "	late	" "$LEDGER"); expect_eq 1
expect_nofile "$LEDGER.pruning"
out=$during; expect_eq "T-1=5.50 T-2=4.50 T-3=0.38 rem=14.12"
lims "$NOW" "$SPENT"; expect_eq "T-1=5.50 T-2=4.50 T-3=0.38 rem=14.12"

name="readers: the sums read ledger.tsv.pruning while it exists"
reset_state
lline $((NOW - 60)) proj T-1 apply 2
mv "$LEDGER" "$LEDGER.pruning"
lline $((NOW - 30)) proj T-1 verify 1
lims "$NOW" "$SPENT"; expect_eq "T-1=3.00 T-2=0.00 T-3=0.00 rem=12.00"

name="prune: a prune that died after its append — the leftover .pruning is finished without counting twice"
prune_fixture
lims "$NOW" "$SPENT"; before=$out
lims "$NOW" 'limits_prune'
cp "$LEDGER" "$T/after"
# the state of a prune killed after its append: the old file still there as .pruning, a stale lock
prune_fixture; mv "$LEDGER" "$LEDGER.pruning"; cp "$T/after" "$LEDGER"
lline $((NOW - 30)) proj T-3 apply 0.25
mkdir "$H/ledger.prune.lock"; touch -t 202001010000 "$H/ledger.prune.lock"
lims "$NOW" 'limits_prune; '"$SPENT"
expect_has "T-1=5.50 T-2=4.50 T-3=0.38 rem=14.12"
expect_nofile "$LEDGER.pruning"
out=$(grep -c "	pruned	" "$LEDGER"); expect_eq 3

name="prune: never in shadow mode"
prune_fixture
cp "$LEDGER" "$T/ledger.before"
lims "$NOW" 'AP_SHADOW=1; limits_prune'
cmp -s "$LEDGER" "$T/ledger.before" && ok || bad "the ledger was pruned in shadow mode"
expect_nofile "$H/ledger.pruned"

# --- autopilot.sh tick and limits ------------------------------------------------------------------------
name="tick: a snapshot over the stop → exit 12 with the reason and the end of the block"
reset_state
snapshot $((NOW - 60)) 90 "$FH_RESET" 10 "$SD_RESET"
run "$NOW" tick; expect_code 12
expect_has "INFO gate passed (phase=window)"
expect_has "INFO limits: five-hour — no step until 2026-11-17 00:00"
[ -e "$T/claude.calls" ] && bad "probe ran with a fresh snapshot" || ok

name="tick: budget spent → exit 12, budget-5h"
reset_state
ledger $((NOW - 60)) 15
run "$NOW" tick; expect_code 12
expect_has "INFO limits: budget-5h — no step until 2026-11-17 03:59"

name="tick: limit-until → exit 12, limit-hit, no probe"
reset_state
echo $((NOW + 600)) > "$H/limit-until"
run "$NOW" tick; expect_code 12
expect_has "INFO limits: limit-hit — no step until 2026-11-16 23:10"
[ -e "$T/claude.calls" ] && bad "probe ran while limit-until blocks" || ok

name="tick: outside the window (reduced) uses the outside stop"
reset_state
conf "schedule.outside = reduced"
snapshot $((NOON - 60)) 45 $((NOON + 3600)) 10 $((NOON + 86400))
run "$NOON" tick; expect_code 12
expect_has "phase=outside"
expect_has "INFO limits: five-hour"
conf

name="tick: stale snapshot → the probe refreshes it; room left → exit 10"
reset_state; STREAM_OK
run "$NOW" tick; expect_code 10
expect_has "INFO probe: snapshot refreshed"
expect_has 'INFO limits: $15.00 may be spent'
[ -f "$LF" ] && ok || bad "no snapshot written by the probe"

name="limits: prints the snapshot, the ledger and the remaining USD"
reset_state
snapshot $((NOW - 300)) 42.5 "$FH_RESET" 12 "$SD_RESET"
ledger $((NOW - 60)) 2.5
ledger $((NOW - 100000)) 20
run "$NOW" limits; expect_code 0
expect_has "snapshot: 5 min old (written 2026-11-16 22:55)"
expect_has "five_hour: 42.5% used, resets 2026-11-17 00:00, stop 85% (window)"
expect_has "seven_day: 12% used, resets 2026-11-17 23:00, stop 80%"
expect_has 'ledger: last 5 h $2.50 of $15 · last 7 days $22.50 of $150'
expect_has 'remaining: $12.50 (reason: ok)'
[ -e "$T/claude.calls" ] && bad "limits ran a probe" || ok

name="limits: no snapshot, a stale one, a blocked one"
rm -f "$LF"
run "$NOW" limits; expect_has "snapshot: none"
snapshot $((NOW - 7300)) 99 "$FH_RESET" 12 "$SD_RESET"
run "$NOW" limits; expect_has "snapshot: stale, 2 h old (max 900 s) — ignored"
expect_has 'remaining: $12.50 (reason: ok)'
snapshot $((NOW - 60)) 99 "$FH_RESET" 12 "$SD_RESET"
run "$NOW" limits; expect_has 'remaining: $0.00 (reason: five-hour, until 2026-11-17 00:00)'

name="limits: a config error → exit 2"
printf 'bogus = 1\n' > "$P/ai/autopilot.conf"
run "$NOW" limits; expect_code 2
conf

name="global budgets: REGENT_BUDGET_FIVE_HOUR_USD / _WEEKLY_USD override the project's keys; per-project keys otherwise"
reset_state
ledger $((NOW - 60)) 2.5
lim "$NOW" window 'REGENT_BUDGET_FIVE_HOUR_USD=4 limits_check; echo "$LIMITS_REMAINING $LIMITS_REASON"'
expect_eq "1.50 ok"
lim "$NOW" window 'REGENT_BUDGET_WEEKLY_USD=2 limits_check; echo "$LIMITS_REMAINING $LIMITS_REASON"'
expect_eq "0.00 budget-week"
lim "$NOW" window 'limits_check; echo "$LIMITS_REMAINING"'
expect_eq "12.50"
lim "$NOW" window 'REGENT_BUDGET_FIVE_HOUR_USD=abc limits_check; echo "$LIMITS_REMAINING $LIMITS_REASON"; REGENT_BUDGET_FIVE_HOUR_USD=abc limits_budgets_check'
expect_has "0.00 budget-5h"
expect_has "ERROR REGENT_BUDGET_FIVE_HOUR_USD 'abc' is not an amount in USD"
printf 'REGENT_BUDGET_FIVE_HOUR_USD=4\n' > "$T/budget.env"
out=$(cd "$P" && env HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" \
  REGENT_AUTOPILOT_ENV="$T/budget.env" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" "$AP" limits 2>&1); code=$?
expect_has 'ledger: last 5 h $2.50 of $4 · last 7 days $2.50 of $150 (budgets: REGENT_BUDGET_FIVE_HOUR_USD, budget.weekly_usd'
expect_has 'remaining: $1.50 (reason: ok)'


# --- the expiring window (limits.expire, E14) ------------------------------------------------------------
X_RESET=$(( NOW + 1200 ))          # the five-hour reset 20 min ahead
# xstate <fh used> [<snapshot age>] [<seconds to the reset>]: a fresh state, a snapshot with seven_day at 10 %
xstate() { reset_state; snapshot $(( NOW - ${2:-100} )) "$1" $(( NOW + ${3:-1200} )) 10 "$SD_RESET"; }
EXP='limits_expiring; echo "rc=$? reset=${EXPIRE_RESET:--}"'
CHK='limits_check; echo "$LIMITS_REMAINING $LIMITS_REASON fit=$LIMITS_FIT expire=${LIMITS_EXPIRE:--}"'

name="config: limits.expire off | fit | step (default off), limits.expire_minutes a whole number 1–120 (default 30)"
conf
lim "$NOW" window 'echo "$CFG_LIMITS_EXPIRE $CFG_LIMITS_EXPIRE_MINUTES"'; expect_eq "off 30"
conf "limits.expire = step" "limits.expire_minutes = 120"
lim "$NOW" window 'echo "$CFG_LIMITS_EXPIRE $CFG_LIMITS_EXPIRE_MINUTES"'; expect_eq "step 120"
conf "limits.expire = always"
lim "$NOW" window 'true'; expect_code 2; expect_has "'always' is not one of off | fit | step"
for v in 121 0 -5 1.5 x; do
  conf "limits.expire_minutes = $v"
  lim "$NOW" window 'true'; expect_code 2; expect_has "'$v' is not a whole number 1-120"
done

conf "limits.expire = fit"
name="limits_expiring: 20 min before the reset, a 100 s old snapshot → 0"
xstate 50
lim "$NOW" window "$EXP"; expect_eq "rc=0 reset=$X_RESET"
name="limits_expiring: 40 min before the reset → 1"
xstate 50 100 2400
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"
name="limits_expiring: exactly limits.expire_minutes before → 0; limits.expire_minutes = 45 takes 40 min"
xstate 50 100 1800
lim "$NOW" window "$EXP"; expect_eq "rc=0 reset=$(( NOW + 1800 ))"
xstate 50 100 2400; conf "limits.expire = fit" "limits.expire_minutes = 45"
lim "$NOW" window "$EXP"; expect_eq "rc=0 reset=$(( NOW + 2400 ))"
conf "limits.expire = fit"
name="limits_expiring: a 400 s old snapshot → 1 (the stricter age), and the probe runs and refreshes it → 0"
xstate 50 400
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"
{ echo '{"type":"system","subtype":"init"}'
  event allowed '{"five_hour":{"utilization":0.5,"resetsAt":'"$X_RESET"'},"seven_day":{"utilization":0.1,"resetsAt":'"$SD_RESET"'}}'
  result 0.0006 probe-sess; } > "$T/stream.jsonl"
lim "$NOW" window 'limits_probe; '"$EXP"
expect_has "INFO probe: snapshot refreshed"
expect_has "rc=0 reset=$X_RESET"
[ "$(grep -c '^ARGS' "$T/claude.calls" 2>/dev/null)" = 1 ] && ok || bad "the probe did not run once"
name="probe: the 400 s old snapshot 40 min before the reset → no probe (fresh by limits.snapshot_max_age)"
xstate 50 400 2400
lim "$NOW" window 'limits_probe'
[ -e "$T/claude.calls" ] && bad "the probe ran outside the expiring window" || ok
name="probe: limits.expire = off → the 400 s old snapshot 20 min before the reset stays, no probe"
xstate 50 400; conf
lim "$NOW" window 'limits_probe'
[ -e "$T/claude.calls" ] && bad "the probe ran with limits.expire = off" || ok
name="limits_expiring: limits.snapshot_max_age below 300 is the stricter age"
xstate 50 200; conf "limits.expire = fit" "limits.snapshot_max_age = 150"
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"
conf "limits.expire = fit"
name="limits_expiring: expire = off → 1"
xstate 50; conf
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"
conf "limits.expire = fit"
name="limits_expiring: seven_day at the weekly stop → 1; seven_day absent → 1 (fail closed)"
reset_state; snapshot $((NOW - 100)) 50 "$X_RESET" 80 "$SD_RESET"
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"
reset_state; snapshot $((NOW - 100)) 50 "$X_RESET" - -
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"
name="limits_expiring: no snapshot, or limit-until in the future → 1"
reset_state
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"
xstate 50; echo $((NOW + 600)) > "$H/limit-until"
lim "$NOW" window "$EXP"; expect_eq "rc=1 reset=-"

name="fit: LIMITS_FIT 1.0 inside the expiring window, 1.3 outside it; the remaining is the ledger's either way"
xstate 50; ledger $((NOW - 60)) 2.5
lim "$NOW" window "$CHK"; expect_eq "12.50 ok fit=1.0 expire=fit"
xstate 50 100 2400; ledger $((NOW - 60)) 2.5
lim "$NOW" window "$CHK"; expect_eq "12.50 ok fit=1.3 expire=-"
name="fit: the five-hour stop still blocks (no step allowance in fit)"
xstate 90
lim "$NOW" window 'REGENT_AUTOPILOT_EXPIRE=1 '"$CHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"

conf "limits.expire = step"
STEPCHK='REGENT_AUTOPILOT_EXPIRE=1 REGENT_AUTOPILOT_TICK=100-1 '"$CHK"
name="step: used 90 % (stop 85) in the window phase → the remaining from the ledger, LIMITS_EXPIRE=step"
xstate 90; ledger $((NOW - 60)) 2.5
lim "$NOW" window "$STEPCHK"; expect_eq "12.50 ok fit=1.0 expire=step"
name="step: below the stop → fit only (the allowance is not needed)"
xstate 50
lim "$NOW" window "$STEPCHK"; expect_eq "15.00 ok fit=1.0 expire=fit"
name="step: outside the window phase → 0.00 five-hour"
xstate 90
lim "$NOW" outside "$STEPCHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
name="step: used 100 → 0.00 five-hour"
xstate 100
lim "$NOW" window "$STEPCHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
name="step: without REGENT_AUTOPILOT_EXPIRE (step or triage by hand) → 0.00 five-hour"
xstate 90
lim "$NOW" window 'REGENT_AUTOPILOT_TICK=100-1 '"$CHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
name="step: 40 min before the reset → 0.00 five-hour (not expiring)"
xstate 90 100 2400
lim "$NOW" window "$STEPCHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
name="step: seven_day at the weekly stop → no allowance, the five-hour block stands; below the five-hour stop → weekly"
reset_state; snapshot $((NOW - 100)) 90 "$X_RESET" 85 "$SD_RESET"
lim "$NOW" window "$STEPCHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
reset_state; snapshot $((NOW - 100)) 50 "$X_RESET" 85 "$SD_RESET"
lim "$NOW" window "$STEPCHK"; expect_eq "0.00 weekly fit=1.3 expire=-"
name="step: a marker of this reset and another tick → closed; of this tick → open; of the last reset → open"
xstate 90; printf '%s\t%s\n' "$X_RESET" 99-9 > "$H/expire.used"
lim "$NOW" window "$STEPCHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
printf '%s\t%s\n' "$X_RESET" 100-1 > "$H/expire.used"
lim "$NOW" window "$STEPCHK"; expect_eq "15.00 ok fit=1.0 expire=step"
printf '%s\t%s\n' $(( X_RESET - 18000 )) 99-9 > "$H/expire.used"
lim "$NOW" window "$STEPCHK"; expect_eq "15.00 ok fit=1.0 expire=step"
printf 'garbage\n' > "$H/expire.used"
lim "$NOW" window "$STEPCHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
name="limits_expire_take: writes <reset> TAB <tick id> (tmp + mv), then the allowance is closed for another tick"
xstate 90
lim "$NOW" window 'REGENT_AUTOPILOT_EXPIRE=1 REGENT_AUTOPILOT_TICK=100-1 limits_check; limits_expire_take 100-1; echo "rc=$?"'
expect_has "rc=0"
out=$(cat "$H/expire.used"); expect_eq "$(printf '%s\t100-1' "$X_RESET")"
lim "$NOW" window 'REGENT_AUTOPILOT_EXPIRE=1 REGENT_AUTOPILOT_TICK=200-2 '"$CHK"; expect_eq "0.00 five-hour fit=1.3 expire=-"
name="limits_expire_take: refused in shadow mode for the real marker (ap_write); outside the window → error"
xstate 90; rm -f "$H/expire.used"
lim "$NOW" window 'AP_SHADOW=1; REGENT_AUTOPILOT_EXPIRE=1 REGENT_AUTOPILOT_TICK=100-1 limits_check; limits_expire_take 100-1; echo "rc=$?"'
expect_has "ERROR shadow mode"
expect_nofile "$H/expire.used"
xstate 90 100 2400
lim "$NOW" window 'limits_check; limits_expire_take 100-1; echo "rc=$?"'
expect_has "rc=1"; expect_nofile "$H/expire.used"

# money: no mode passes the five-hour or weekly budget (the keys or REGENT_BUDGET_*); the ledger at 0 stays 0
for mode in off fit step; do
  conf "limits.expire = $mode"
  name="ledger at 0 → 0.00 (expire = $mode)"
  xstate 90; ledger $((NOW - 60)) 15
  lim "$NOW" window "$STEPCHK"; expect_has "0.00 "
  xstate 50; ledger $((NOW - 60)) 15
  lim "$NOW" window "$STEPCHK"; expect_eq "0.00 budget-5h fit=1.3 expire=-"
  name="the five-hour budget caps the remaining (expire = $mode)"
  xstate 50; ledger $((NOW - 60)) 12
  lim "$NOW" window "$STEPCHK"; expect_has "3.00 ok "
  name="REGENT_BUDGET_FIVE_HOUR_USD and REGENT_BUDGET_WEEKLY_USD cap the remaining (expire = $mode)"
  xstate 50; ledger $((NOW - 60)) 2.5
  lim "$NOW" window 'REGENT_BUDGET_FIVE_HOUR_USD=4 '"$STEPCHK"; expect_has "1.50 ok "
  lim "$NOW" window 'REGENT_BUDGET_WEEKLY_USD=3 '"$STEPCHK"; expect_has "0.50 ok "
  lim "$NOW" window 'REGENT_BUDGET_WEEKLY_USD=2 '"$STEPCHK"; expect_eq "0.00 budget-week fit=1.3 expire=-"
  name="the weekly budget caps the remaining (expire = $mode)"
  xstate 90; ledger $((NOW - 100000)) 149
  lim "$NOW" window "$STEPCHK"
  case "$mode" in step) expect_eq "1.00 ok fit=1.0 expire=step" ;; *) expect_has "0.00 five-hour" ;; esac
done

name="limits: the expire line — off, fit expiring, step with the extra step used"
conf
xstate 50
run "$NOW" limits; expect_has "expire: off — the five-hour window resets in 20 min"
expect_not "(expiring"
conf "limits.expire = fit"
run "$NOW" limits; expect_has "expire: fit — the five-hour window resets in 20 min (expiring: the last 30 min, factor 1.0)"
conf "limits.expire = step"
printf '%s\t%s\n' "$X_RESET" 100-1 > "$H/expire.used"
run "$NOW" limits; expect_has "expire: step — the five-hour window resets in 20 min (expiring: the last 30 min, factor 1.0), the extra step used for this reset"
reset_state
run "$NOW" limits; expect_has "expire: step — no five-hour reset ahead in the snapshot"
name="limits by hand never takes the step allowance (REGENT_AUTOPILOT_EXPIRE in the environment is dropped)"
xstate 90
out=$(cd "$P" && env HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" \
  REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_EXPIRE=1 "$BASH" "$AP" limits 2>&1); code=$?
expect_has 'remaining: $0.00 (reason: five-hour'
name="tick: step at 90 % 20 min before the reset → the INFO limits line names the expiring window and the extra step"
xstate 90
run "$NOW" tick; expect_code 10
expect_has 'INFO limits: $15.00 may be spent (expiring window: resets 23:20, factor 1.0, one step past the five-hour stop)'
expect_nofile "$H/expire.used"
conf

# --- the expiring weekly window (limits.weekly_expire) -----------------------------------------------------
# wstate <sd used> [<snapshot age>] [<seconds to the weekly reset>] [<fh used>]: the five-hour reset 3 h ahead
wstate() { reset_state; snapshot $(( NOW - ${2:-100} )) "${4:-10}" $(( NOW + 10800 )) "$1" $(( NOW + ${3:-3600} )); }
WCHK='limits_check; echo "$LIMITS_REMAINING $LIMITS_REASON fit=$LIMITS_FIT weekly=${LIMITS_WEEKLY:--}"'
WTICK='REGENT_AUTOPILOT_EXPIRE=1 REGENT_AUTOPILOT_TICK=100-1 '"$WCHK"

name="config: limits.weekly_expire off | fit | step, _minutes 1–360, _stop a percentage; the defaults"
conf
lim "$NOW" window 'echo "$CFG_LIMITS_WEEKLY_EXPIRE $CFG_LIMITS_WEEKLY_EXPIRE_MINUTES $CFG_LIMITS_WEEKLY_EXPIRE_STOP"'; expect_eq "off 120 99"
conf "limits.weekly_expire = step" "limits.weekly_expire_minutes = 360" "limits.weekly_expire_stop = 97"
lim "$NOW" window 'echo "$CFG_LIMITS_WEEKLY_EXPIRE $CFG_LIMITS_WEEKLY_EXPIRE_MINUTES $CFG_LIMITS_WEEKLY_EXPIRE_STOP"'; expect_eq "step 360 97"
for v in "limits.weekly_expire = on" "limits.weekly_expire_minutes = 361" "limits.weekly_expire_minutes = 0" "limits.weekly_expire_stop = 101"; do
  conf "$v"; lim "$NOW" window 'true'; expect_code 2
done
name="weekly: off → the weekly stop as before, no factor"
conf "limits.weekly_stop = 95"
wstate 96; lim "$NOW" window "$WTICK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
wstate 50; lim "$NOW" window "$WTICK"; expect_eq "15.00 ok fit=1.3 weekly=-"

conf "limits.weekly_stop = 95" "limits.weekly_expire = step"
name="weekly step: 96 % (stop 95), the reset in 60 min, a fresh snapshot → open; below the stop → fit"
wstate 96; lim "$NOW" window "$WTICK"; expect_eq "15.00 ok fit=1.0 weekly=step"
wstate 50; lim "$NOW" window "$WTICK"; expect_eq "15.00 ok fit=1.0 weekly=fit"
name="weekly step: exactly limits.weekly_expire_minutes before → open; a minute more, 3 h → the stop"
wstate 96 100 7200; lim "$NOW" window "$WTICK"; expect_eq "15.00 ok fit=1.0 weekly=step"
wstate 96 100 7260; lim "$NOW" window "$WTICK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
wstate 96 100 10800; lim "$NOW" window "$WTICK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
name="weekly step: a 10 min old snapshot → the stop (fail closed)"
wstate 96 600; lim "$NOW" window "$WTICK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
name="weekly step: 98.9 % → open; 99 % → stop at limits.weekly_expire_stop"
wstate 98.9; lim "$NOW" window "$WTICK"; expect_eq "15.00 ok fit=1.0 weekly=step"
wstate 99; lim "$NOW" window "$WTICK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
name="weekly step: by hand (no REGENT_AUTOPILOT_EXPIRE) and outside the window phase → the stop"
wstate 96; lim "$NOW" window "$WCHK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
lim "$NOW" outside "$WTICK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
name="weekly step: limit-until, the five-hour stop and a spent budget still block"
wstate 96; echo $((NOW + 600)) > "$H/limit-until"; lim "$NOW" window "$WTICK"; expect_eq "0.00 limit-hit fit=1.3 weekly=-"
wstate 96 100 3600 90; lim "$NOW" window "$WTICK"; expect_eq "0.00 five-hour fit=1.3 weekly=-"
wstate 96; ledger $((NOW - 60)) 15; lim "$NOW" window "$WTICK"; expect_eq "0.00 budget-5h fit=1.3 weekly=-"
name="weekly step: a weekly_expire_stop below weekly_stop never lowers the stop"
conf "limits.weekly_stop = 95" "limits.weekly_expire = step" "limits.weekly_expire_stop = 60"
wstate 70; lim "$NOW" window "$WTICK"; expect_eq "15.00 ok fit=1.0 weekly=fit"
name="weekly fit: the factor below the stop, no step past it"
conf "limits.weekly_stop = 95" "limits.weekly_expire = fit"
wstate 50; lim "$NOW" window "$WTICK"; expect_eq "15.00 ok fit=1.0 weekly=fit"
wstate 96; lim "$NOW" window "$WTICK"; expect_eq "0.00 weekly fit=1.3 weekly=-"
name="both windows expiring at step: past both stops; limits.expire alone stays closed at the weekly stop"
conf "limits.weekly_stop = 95" "limits.weekly_expire = step" "limits.expire = step"
reset_state; snapshot $((NOW - 100)) 90 $((NOW + 1200)) 96 $((NOW + 3600))
lim "$NOW" window "$WTICK"'; echo "$LIMITS_EXPIRE"'; expect_eq "15.00 ok fit=1.0 weekly=step
step"
conf "limits.weekly_stop = 95" "limits.expire = step"
lim "$NOW" window "$WTICK"; expect_eq "0.00 five-hour fit=1.3 weekly=-"

name="weekly probe: a 400 s old snapshot is refreshed near the weekly reset only, and only with the key on"
conf "limits.weekly_expire = step"
{ event allowed '{"five_hour":{"utilization":0.1,"resetsAt":'"$((NOW + 10800))"'},"seven_day":{"utilization":0.9,"resetsAt":'"$((NOW + 3600))"'}}'
  result 0.0006 probe-sess; } > "$T/probe.jsonl"
wstate 90 400; cp "$T/probe.jsonl" "$T/stream.jsonl"
lim "$NOW" window "limits_probe; $WTICK"
expect_has "INFO probe: snapshot refreshed"; expect_has "ok fit=1.0 weekly=step"
wstate 90 400 10800; lim "$NOW" window 'limits_probe'; expect_nofile "$T/claude.calls"
conf; wstate 90 400; lim "$NOW" window 'limits_probe'; expect_nofile "$T/claude.calls"

name="limits: the weekly expire line only with the key on"
wstate 96; run "$NOW" limits; expect_not "weekly expire"
conf "limits.weekly_expire = step"
run "$NOW" limits
expect_has "weekly expire: step — the weekly window resets in 60 min (expiring: the last 120 min, factor 1.0, a tick in the window stops at 99%)"
expect_has 'remaining: $0.00 (reason: weekly'
name="status: what a tick would do — open in the window, not outside it"
run "$NOW" status; expect_code 0
expect_has "expiring weekly window open until 2026-11-17 00:00 (limits.weekly_expire = step, weekly stop 99%)"
expect_has "limits: ok"; expect_not "state: Limits"
conf "limits.weekly_expire = step" "schedule.window = 01:00-07:00"
run "$NOW" status; expect_not "expiring weekly window"; expect_has "limits: weekly"
name="tick: the INFO limits line names the expiring weekly window"
conf "limits.weekly_expire = step"
wstate 96; run "$NOW" tick; expect_code 10
expect_has 'INFO limits: $15.00 may be spent (expiring weekly window: resets 00:00, factor 1.0, past limits.weekly_stop up to 99%)'

name="doctor: the setting, and a WARN when schedule.window never overlaps the minutes before the reset"
D="never overlaps the last 120 min before the weekly reset"
wstate 50; run "$NOW" doctor
expect_has "OK limits.weekly_expire: step — the last 120 min before the weekly reset, a tick in the window stops at 99% instead of 80%"
expect_not "$D"
wstate 50 100 $((23 * 3600)); run "$NOW" doctor; expect_has "$D (2026-11-17 22:00) — it never opens"
name="doctor: a reset that passed counts a week on; a day outside schedule.days"
wstate 50 100 -3600; run "$NOW" doctor; expect_has "$D (2026-11-23 22:00)"
conf "limits.weekly_expire = step" "schedule.days = tue"
wstate 50; run "$NOW" doctor; expect_has "$D"
name="doctor: outside = reduced — fit still applies there, step warns"
conf "limits.weekly_expire = fit" "schedule.outside = reduced"
wstate 50 100 $((23 * 3600)); run "$NOW" doctor; expect_has "OK limits.weekly_expire: fit"; expect_not "$D"
conf "limits.weekly_expire = step" "schedule.outside = reduced"
run "$NOW" doctor; expect_has "no step passes limits.weekly_stop"
name="doctor: a stop of 100, a stop not above weekly_stop, no snapshot, off"
conf "limits.weekly_expire = step" "limits.weekly_expire_stop = 100"; run "$NOW" doctor; expect_has "limits.weekly_expire_stop = 100 can block"
conf "limits.weekly_expire = step" "limits.weekly_expire_stop = 80"; run "$NOW" doctor; expect_has "is not above limits.weekly_stop = 80"
reset_state; run "$NOW" doctor; expect_has "the weekly reset is unknown"
conf; run "$NOW" doctor; expect_not "weekly_expire"

name="probe: claude and its watchdog run in a subshell — a watchdog killed at once never runs the tick's EXIT trap"
reset_state; conf; rm -f "$T/stream.jsonl"; echo 1 > "$T/claude.exit"
lim "$NOW" window 'wait() { [ "$BASH_SUBSHELL" -gt 0 ] || echo TOP-LEVEL-WAIT; builtin wait "$@"; }; limits_probe'
expect_has "INFO probe failed"; expect_not "TOP-LEVEL-WAIT"
rm -f "$T/claude.exit"

echo "autopilot-limits.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
