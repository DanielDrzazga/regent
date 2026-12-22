#!/usr/bin/env bash
# Tests for the autopilot morning report (scripts/autopilot/report.sh, `autopilot.sh report`, the report in `tick`).
# A fixture night: ticks.log, the ledger and worktree files written inline; a stateful fake `curl` first on PATH
# serves a GitHub tracker from a JSON state file and answers the webhook (nothing is sent anywhere); a fake `claude`
# that only logs (no tick here reaches a session). No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-report.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-report-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-report.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC
D16=1794787200                    # Mon 2026-11-16 00:00 UTC
W_START=$((D16 + 79200))          # Mon 22:00
W_END=$((D16 + 86400 + 25200))    # Tue 07:00
NOW=$((D16 + 86400 + 28800))      # Tue 08:00 — after the window, outside it
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"
TAB=$(printf '\t')
HOOK_URL="https://hooks.example.invalid/services/SECRET-HOOK-123"

# ------------------------------------------------------------------ fake curl
# State $FAKE_STATE: {issues: [{key, title, author, labels, created}], comments: [{key, body, author, created}],
# created: [key…]} (a posted comment has key and body only).
# The webhook: any URL on hooks.example.invalid → the body into $FAKE_HOOK_BODY, status $FAKE_HOOK_STATUS (default 200).
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
method=GET out=/dev/stdout w="" data="" argv="$*"
while [ $# -gt 0 ]; do
  case "$1" in -X) method=$2; shift ;; -o) out=$2; shift ;; -w) w=$2; shift ;; --data-binary) data=${2#@}; shift ;; esac
  shift
done
url=""
while IFS= read -r line; do case "$line" in url*) url=${line#*= \"}; url=${url%\"} ;; esac; done
S=$FAKE_STATE
echo "CALL $method ${url%%\?*}" >> "$FAKE_LOG"
echo "ARGV $argv" >> "$FAKE_LOG"
path=${url%%\?*}; page=1
case "$url" in *page=[0-9]*) page=$(printf '%s' "$url" | sed -n 's/.*[?&]page=\([0-9]*\).*/\1/p') ;; esac
upd() { jq "$@" "$S" > "$S.tmp" && mv "$S.tmp" "$S"; }
status=200; body='{}'
GH='https://api\.github\.com/repos/acme/app'
if [[ $url =~ ^https://hooks\.example\.invalid/ ]]; then
  cp "$data" "$FAKE_HOOK_BODY"; status=${FAKE_HOOK_STATUS:-200}; body=ok
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues$ ]] && [ "$(jq -r '.issues | type' "$S")" != array ]; then
  if [[ $url == *labels=regent-stop* ]]; then body='[]'; else status=500; fi
  [ "$status" = 200 ] || body='{"message":"Server Error"}'
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | {number: (.key | tonumber), state: "open", title, user: {login: .author}, created_at: .created,
              labels: [.labels[] | {name: .}], type: {id: 1, name: "regent-needs-human"}}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues/([0-9]+)/comments$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {user: {login: (.author // "bot")},
              created_at: (.created // "2026-11-17T08:00:00Z"), body}]' "$S"); fi
elif [ "$method" = POST ] && [[ $path =~ ^$GH/issues$ ]]; then
  upd --slurpfile d "$data" '.created += [$d[0]]'
  status=201; body=$(jq '{number: (76 + (.created | length))}' "$S")
elif [ "$method" = POST ] && [[ $path =~ ^$GH/issues/([0-9]+)/comments$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --slurpfile d "$data" '.comments += [{key: $k, body: $d[0].body}]'
  status=201; body='{"created_at":"2026-11-17T08:00:00Z"}'
else
  status=404; body='{"message":"Not Found"}'; echo "UNMATCHED $method $url" >> "$FAKE_LOG"
fi
printf '%s' "$body" > "$out"
[ -n "$w" ] && printf '%s' "$status"
[ "$status" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"
printf '#!/bin/sh\necho "claude $*" >> "%s/claude.calls"\nexit 1\n' "$T" > "$T/bin/claude"
chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
# fresh [config lines…]: a project (GitHub, window 22:00-07:00, outside = off), an empty autopilot home and tracker
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"; HOOK_BODY="$S/hook.json"
  : > "$LOG"; rm -f "$T/claude.calls"
  printf '{"issues":[],"comments":[],"created":[]}\n' > "$STATE"
  P="$S/proj"
  mkdir -p "$P/ai/docs"
  # the test's own lines override these defaults
  { printf '%s\n' "$@"
    printf '%s\n' "tracker = github" "tracker.project = acme/app" "enabled = true" "schedule.window = 22:00-07:00" \
      "allowed_authors = alice" "budget.five_hour_usd = 20" "budget.weekly_usd = 100" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/ai/autopilot.conf"
  PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
  mkdir -p "$PD"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
  printf 'REGENT_REPORT_WEBHOOK=%s\n' "$HOOK_URL" > "$S/env"; chmod 600 "$S/env"
}
SN=0
# issue <key> <author> <labels> <title>
issue() {
  jq --arg k "$1" --arg a "$2" --arg l "$3" --arg t "$4" \
    '.issues += [{key: $k, author: $a, labels: ($l | split(",")), created: "2026-11-10T10:00:00Z", title: $t}]' \
    "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}
# tl <HH:MM:SS of Mon 16 or Tue 17 as "16T22:00:05"> <line…>: a ticks.log line of this project
tl() { printf '2026-11-%s proj %s\n' "$1" "$2" >> "$H/ticks.log"; }
# ledger <epoch> <project> <key> <step> <usd>
ledger() { printf '%s\t%s\t%s\t%s\t%s\tsess\n' "$@" >> "$H/ledger.tsv"; }
# wt <change> <file under the worktree> <text>: a worktree file of this host (the worktree marked by a .git file)
wt() { mkdir -p "$PD/wt/$1/$(dirname "$2")"; : > "$PD/wt/$1/.git"; printf '%s\n' "$3" > "$PD/wt/$1/$2"; }

# run <now> <args…>: autopilot.sh in the project
run() {
  local now=$1; shift
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$S/env" REGENT_AUTOPILOT_NOW="$now" REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" \
    REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" FAKE_HOOK_BODY="$HOOK_BODY" \
    ${HOOK_STATUS:+FAKE_HOOK_STATUS=$HOOK_STATUS} "$BASH" "$AP" "$@" 2>&1)
  code=$?
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
# section <name>: the lines of "## <name>" in $out, up to the next heading
section() { printf '%s\n' "$out" | awk -v h="## $1" '$0 == h { on = 1; next } on && /^#/ { exit } on && NF'; }

# a night: one delivery, a needs-human with two questions, a Draft to review, one in progress, one failed, a tracker
# error, limits for 45 min, spend; and lines that must not count (another project, before the window)
night() {
  issue 2 alice "regent,regent-review" "Add ping"
  issue 3 alice "regent,regent-needs-human" 'Fix "quoted" login'
  issue 4 alice "regent,regent-working" "Refactor auth"
  issue 5 alice "regent,regent-failed" "Big change"
  issue 6 alice "regent,regent-spec-review" "New export"
  issue 7 alice "regent,size:S" "Small fix"
  issue 8 mallory "regent,regent-needs-human" "Foreign"
  tl 16T21:00:00 "TICK 0 phase=outside picked=9 step=deliver outcome=deliver spent=0.00 remaining=10.00 foreign=0"
  tl 16T22:00:05 "PICK 6 propose est=4.00 remaining=20.00 size=M"
  tl 16T22:00:05 "MR 6 draft https://github.com/acme/app/pull/40"
  tl 16T22:00:06 "TICK 0 phase=window picked=6 step=spec-review outcome=spec-review spent=0.00 remaining=19.99 foreign=1"
  tl 16T23:00:00 "PICK 2 verify est=3.00 remaining=19.99 size=M"
  tl 16T23:00:00 "TICK 0 phase=window picked=2 step=verify outcome=advanced spent=2.25 remaining=17.74 foreign=1"
  tl 16T23:15:00 "MR 2 ready https://github.com/acme/app/pull/41"
  tl 16T23:15:00 "TICK 0 phase=window picked=2 step=deliver outcome=deliver spent=0.00 remaining=17.74 foreign=1"
  tl 16T23:30:00 "TICK 3 phase=window picked=3 step=propose outcome=needs-human spent=0.00 remaining=17.74 foreign=1"
  tl 17T00:30:00 "TICK 2 phase=window picked=- step=- outcome=- spent=0.00 remaining=17.74 foreign=0"
  tl 17T01:00:00 "TICK 12 phase=window picked=- step=- outcome=- spent=0.00 remaining=0.00 foreign=1"
  tl 17T01:15:00 "TICK 12 phase=window picked=- step=- outcome=- spent=0.00 remaining=0.00 foreign=1"
  tl 17T01:45:00 "TICK 10 phase=window picked=- step=- outcome=- spent=0.00 remaining=5.00 foreign=1"
  tl 17T03:00:00 "TICK 0 phase=window picked=4 step=apply outcome=advanced spent=1.50 remaining=3.50 foreign=1"
  tl 17T03:30:00 "TICK 3 phase=window picked=5 step=apply outcome=failed spent=0.00 remaining=3.50 foreign=1"
  printf '2026-11-17T02:00:00 other TICK 0 phase=window picked=1 step=deliver outcome=deliver spent=3.00 remaining=1 foreign=0\n' >> "$H/ticks.log"
  ledger $((W_START + 60)) proj - probe 0.01
  ledger $((W_START + 3600)) proj 2 verify 2.25
  ledger $((D16 + 86400 + 10800)) proj 4 apply 1.50
  ledger $((D16 + 86400 + 14400)) other 1 apply 3.00
  ledger $((W_START - 172800)) proj 1 propose 10.00
  wt 3-fix-quoted-login .autopilot/propose-1.report.md "## NEEDS HUMAN
1. Which login provider? — recommended: OAuth (simplest); alternative: SAML
2. Keep the old route? — recommended: yes (clients); alternative: no"
  wt 4-refactor-auth ai/changes/4-refactor-auth/tasks.md "- [x] T-01: a
- [x] T-02: b
- [ ] T-03: c"
  wt 5-big-change .autopilot/apply-1.report.md "Regent autopilot: \`apply\` exceeded budget.per_task_usd (\$25)"
}

# ================================================================== the report's content
name="report of a fixture night: header, sections in order, each section's content"
fresh
night
run "$NOW" report
expect_code 0
expect_has "# Regent autopilot · proj · window 2026-11-16 22:00 – 2026-11-17 07:00"
expect_eq "$(printf '%s\n' "$out" | grep '^## ' | tr '\n' '|')" "## Needs you|## Delivered|## In progress|## Failed|## Spend|## Limits|## Next|"
expect_eq "$(section 'Needs you')" '- [#3](https://github.com/acme/app/issues/3) Fix "quoted" login — needs a person: 2 questions; answer in a comment, then remove `regent-needs-human`
- [#6](https://github.com/acme/app/issues/6) New export — Draft proposal to review: https://github.com/acme/app/pull/40; accept it with `regent-approved`'
expect_eq "$(section Delivered)" "- [#2](https://github.com/acme/app/issues/2) Add ping — MR: https://github.com/acme/app/pull/41"
expect_eq "$(section 'In progress')" '- [#4](https://github.com/acme/app/issues/4) Refactor auth — last step `apply` (advanced) · tasks 2/3'
expect_eq "$(section Failed)" '- [#5](https://github.com/acme/app/issues/5) Big change — apply exceeded budget.per_task_usd ($25)
- 1 tick ended with a tracker or config error (exit 2) — the ERROR line is in schedule.log'
expect_eq "$(section Spend)" '- this window: $3.76 in 2 sessions
- last 5 h at the window end: $4.50 of $20 (budget.five_hour_usd)
- last 7 days: $16.76 of $100 (budget.weekly_usd)'
expect_eq "$(section Limits)" '- 2 ticks blocked by limits, for ≈ 0h 45min — `autopilot.sh limits` shows the reason'
# the queue: #4 in flight (no proposal on disk: its whole M cycle 4 + 6 × 1.5 + 3) and #7 new (S: 2 + 3 × 1.5 + 2)
expect_eq "$(section Next)" '- 2 issues runnable — est $24.50 to finish (a new issue: its whole cycle; one in flight: the steps it has left)'

name="Spend lists the steps picked in the expiring weekly window"
fresh
night
tl 17T04:00:00 "PICK 4 apply est=1.50 remaining=9.00 size=M type=feature autonomy=mr max_size=M weekly_expire=fit model=sonnet"
tl 17T04:15:00 "PICK 7 verify est=2.00 remaining=9.00 size=S type=feature autonomy=mr max_size=M expire=fit weekly_expire=step"
run "$NOW" report
expect_code 0
expect_eq "$(section Spend | tail -n 1)" '- 2 steps in the expiring weekly window (1 past limits.weekly_stop): 4 apply, 7 verify'
expect_not "Foreign"
expect_not "#9"
expect_eq "$(grep -c '^CALL GET https://api.github.com/repos/acme/app/issues$' "$LOG")" 1
expect_eq "$(grep -cE '^CALL (POST|PUT|PATCH|DELETE)' "$LOG")" 0

name="Next with archive = in-mr: the archive session is part of every cycle left (4 + 6 × 1.5 + 3 + 1.5 and 2 + 3 × 1.5 + 2 + 1)"
fresh "archive = in-mr"
night
run "$NOW" report
expect_code 0
expect_eq "$(section Next)" '- 2 issues runnable — est $27.00 to finish (a new issue: its whole cycle; one in flight: the steps it has left)'

name="In progress: an issue another host works on gets that host's last runner comment; one this host ticked costs no call"
fresh
night
issue 9 alice "regent,regent-working" "Other host work"
jq '.comments += [
  {key: "9", author: "bot", created: "2026-11-16T22:10:00Z", body: "Regent autopilot: started on hostB, branch regent/9-other-host-work"},
  {key: "9", author: "bot", created: "2026-11-17T03:00:00Z", body: "apply done · ≈ $1.00 · 2/5 · hostB\nmore"},
  {key: "9", author: "bot", created: "2026-11-17T03:30:00Z", body: "Regent autopilot: `/regent status` (alice) — status on hostB"},
  {key: "9", author: "alice", created: "2026-11-17T04:00:00Z", body: "looks good"}]' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
run "$NOW" report
expect_eq "$(section 'In progress')" '- [#4](https://github.com/acme/app/issues/4) Refactor auth — last step `apply` (advanced) · tasks 2/3
- [#9](https://github.com/acme/app/issues/9) Other host work — no step in this window — on hostB: apply done · ≈ $1.00 · 2/5 · hostB (2026-11-17T03:00:00Z)'
expect_eq "$(grep -c '^CALL GET https://api.github.com/repos/acme/app/issues/9/comments$' "$LOG")" 1
expect_eq "$(grep -c '^CALL GET https://api.github.com/repos/acme/app/issues/4/comments$' "$LOG")" 0
expect_eq "$(grep -cE '^CALL (POST|PUT|PATCH|DELETE)' "$LOG")" 0
name="… at most 10 comments calls per report"
fresh
i=20
while [ "$i" -lt 32 ]; do issue "$i" alice "regent,regent-working" "Elsewhere $i"; i=$((i + 1)); done
tl 16T22:15:00 "TICK 10 phase=window picked=- step=- outcome=- spent=0.00 remaining=20.00 foreign=0"
ledger $((W_START + 600)) proj - probe 0.01
ledger $((W_START + 700)) proj 20 apply 1.00
run "$NOW" report
expect_eq "$(section 'In progress' | wc -l | tr -d ' ')" 12
expect_eq "$(grep -cE '^CALL GET https://api.github.com/repos/acme/app/issues/[0-9]+/comments$' "$LOG")" 10

name="no activity: one line (and how many issues wait for a person)"
fresh
issue 3 alice "regent,regent-needs-human" "Waiting"
tl 16T22:15:00 "TICK 10 phase=window picked=- step=- outcome=- spent=0.00 remaining=20.00 foreign=0"
tl 16T22:30:00 "TICK 11 phase=window picked=- step=- outcome=- spent=0.00 remaining=- foreign=0"
run "$NOW" report
expect_code 0
expect_eq "$out" "Regent autopilot · proj · window 2026-11-16 22:00 – 2026-11-17 07:00: no activity · 1 issue waits for you"
fresh
run "$NOW" report
expect_eq "$out" "Regent autopilot · proj · window 2026-11-16 22:00 – 2026-11-17 07:00: no activity"

name="the tracker list fails: the report still comes, with a note"
fresh
night
jq '.issues = "broken"' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
run "$NOW" report
expect_code 0
expect_has 'The tracker list failed'
expect_has "## Spend"
expect_not "## Needs you"

name="report --window: the window that starts on that day; a midnight-crossing window belongs to its start day"
fresh
night
run $((NOW + 3 * 86400)) report --window 2026-11-16
expect_has "window 2026-11-16 22:00 – 2026-11-17 07:00"
expect_has "## Delivered"
run "$NOW" report --window 2026-11-17
expect_eq "$out" "Regent autopilot · proj · window 2026-11-17 22:00 – 2026-11-18 07:00: no activity · 2 issues wait for you"
fresh "schedule.days = mon"
run "$NOW" report --window 2026-11-17
expect_has "INFO no window starts on 2026-11-17"
run "$NOW" report --window 17.11.2026
expect_code 2
run "$NOW" report --bogus
expect_code 2

# ================================================================== the report in tick
name="tick after the window: the report into reports/<project>-<start day>.md, the marker, exit 11 as before"
fresh
night
run "$NOW" tick
expect_code 11
expect_has "INFO morning report: $H/reports/proj-2026-11-16.md"
expect_has "TICK 11 phase=off"
[ -f "$H/reports/proj-2026-11-16.md" ] && ok || bad "no report file"
grep -q '^## Delivered' "$H/reports/proj-2026-11-16.md" && ok || bad "the report file lacks its sections"
expect_eq "$(cat "$PD/report.last" 2>/dev/null)" 2026-11-16
grep -q "proj REPORT 2026-11-16 file" "$H/ticks.log" && ok || bad "no REPORT line in ticks.log"
[ -e "$T/claude.calls" ] && bad "claude ran" || ok
[ -d "$PD/lock" ] && bad "the lock was left behind" || ok

name="the marker prevents a second report of the same window"
run $((NOW + 900)) tick
expect_code 11
expect_not "morning report"
expect_eq "$(ls "$H/reports" | wc -l | tr -d ' ')" 1
name="… and the next window gets its own"
run $((NOW + 86400)) tick
expect_has "INFO morning report: $H/reports/proj-2026-11-17.md"
expect_eq "$(ls "$H/reports" | wc -l | tr -d ' ')" 2

name="a tick inside a window reports the last one before its own work"
fresh "schedule.window = 00:00-00:00"
run "$NOW" tick
expect_has "INFO morning report: $H/reports/proj-2026-11-16.md"
expect_has "INFO gate passed (phase=window)"
expect_has "TICK 10 phase=window"

name="no report while disabled, stopped, or in shadow mode"
fresh "enabled = false"
run "$NOW" tick
expect_not "morning report"
fresh
mkdir -p "$H"; : > "$H/STOP"
run "$NOW" tick
expect_not "morning report"
fresh "mode = shadow"
run "$NOW" tick
expect_not "morning report"
[ -d "$H/reports" ] && bad "shadow mode wrote a report" || ok

# ================================================================== delivery
name="webhook: valid JSON {text} with the report (quotes, newlines); the URL never printed or on curl's command line"
fresh "report = webhook"
night
run "$NOW" tick
expect_code 11
expect_has "INFO report sent to the webhook"
jq -e 'keys == ["text"]' "$HOOK_BODY" >/dev/null 2>&1 && ok || bad "webhook body is not {text}: $(cat "$HOOK_BODY" 2>/dev/null)"
jq -j .text "$HOOK_BODY" > "$S/hook.txt" 2>/dev/null
cmp -s "$S/hook.txt" "$H/reports/proj-2026-11-16.md" && ok || bad "the webhook text differs from the report file"
grep -qF 'Fix "quoted" login' "$S/hook.txt" && ok || bad "the quoted title did not survive"
grep -q "ARGV.*--max-time 10" "$LOG" && ok || bad "no 10 s timeout"
expect_not "SECRET-HOOK"
{ grep "^ARGV" "$LOG"; cat "$H/ticks.log"; } | grep -q "SECRET-HOOK" && bad "the webhook URL leaked into argv or ticks.log" || ok
grep -q "proj REPORT 2026-11-16 webhook" "$H/ticks.log" && ok || bad "no REPORT line"

name="webhook failure: logged, the tick's exit code unchanged, the URL not printed"
fresh "report = webhook"
night
HOOK_STATUS=500 run "$NOW" tick
expect_code 11
expect_has "WARN the report webhook failed (curl exit 22, HTTP 500)"
expect_not "SECRET-HOOK"
grep -q "proj REPORT 2026-11-16 webhook failed" "$H/ticks.log" && ok || bad "the failure is not in ticks.log"
expect_eq "$(cat "$PD/report.last" 2>/dev/null)" 2026-11-16
name="webhook failure: report.pending with the first try in 15 min; a tick before it sends nothing"
fresh "report = webhook"
night
HOOK_STATUS=500 run "$NOW" tick
expect_has "INFO the report of 2026-11-16 is sent again (webhook) from 2026-11-17 08:15"
expect_eq "$(cat "$PD/report.pending" 2>/dev/null)" "2026-11-16 webhook 1 $((NOW + 900))"
rm -f "$HOOK_BODY"
run $((NOW + 600)) tick
expect_code 11
[ -e "$HOOK_BODY" ] && bad "sent before its time" || ok
expect_eq "$(cat "$PD/report.pending" 2>/dev/null)" "2026-11-16 webhook 1 $((NOW + 900))"
name="… at its time: the stored file again (not rebuilt), success removes report.pending"
echo "stored, not rebuilt" >> "$H/reports/proj-2026-11-16.md"
run $((NOW + 900)) tick
expect_code 11
expect_has "INFO the report of 2026-11-16: retry 1 of 3 (webhook)"
expect_has "INFO report sent to the webhook"
jq -j .text "$HOOK_BODY" > "$S/hook.txt" 2>/dev/null
cmp -s "$S/hook.txt" "$H/reports/proj-2026-11-16.md" && ok || bad "the retry did not send the stored file"
[ -e "$PD/report.pending" ] && bad "report.pending stays after a success" || ok
grep -q "proj REPORT 2026-11-16 webhook retry 1$" "$H/ticks.log" && ok || bad "no retry line in ticks.log"
expect_eq "$(ls "$H/reports" | wc -l | tr -d ' ')" 1
expect_not "SECRET-HOOK"

name="webhook failing on: the next tries after 1 h and 4 h, then given up after 3 retries with a WARN"
fresh "report = webhook"
night
HOOK_STATUS=500 run "$NOW" tick
HOOK_STATUS=500 run $((NOW + 900)) tick
grep -q "proj REPORT 2026-11-16 webhook retry 1 failed" "$H/ticks.log" && ok || bad "no failed retry line"
expect_eq "$(cat "$PD/report.pending" 2>/dev/null)" "2026-11-16 webhook 2 $((NOW + 900 + 3600))"
HOOK_STATUS=500 run $((NOW + 4500)) tick
expect_eq "$(cat "$PD/report.pending" 2>/dev/null)" "2026-11-16 webhook 3 $((NOW + 4500 + 14400))"
HOOK_STATUS=500 run $((NOW + 18900)) tick
expect_code 11
expect_has "WARN the report of 2026-11-16 was not delivered (webhook) — gave up after 3 retries"
[ -e "$PD/report.pending" ] && bad "report.pending stays after giving up" || ok
grep -q "proj REPORT 2026-11-16 webhook gave up" "$H/ticks.log" && ok || bad "no gave-up line"
[ -f "$H/reports/proj-2026-11-16.md" ] && ok || bad "the report file is gone"
rm -f "$HOOK_BODY"
run $((NOW + 19800)) tick
[ -e "$HOOK_BODY" ] && bad "sent after giving up" || ok

name="a newer window's report gives the pending one up and is delivered itself"
fresh "report = webhook"
night
HOOK_STATUS=500 run "$NOW" tick
run $((NOW + 86400)) tick
expect_has "WARN the report of 2026-11-16 was not delivered (webhook) — gave up: the report of 2026-11-17 is due"
grep -q "proj REPORT 2026-11-16 webhook gave up" "$H/ticks.log" && ok || bad "no gave-up line"
grep -q "proj REPORT 2026-11-17 webhook$" "$H/ticks.log" && ok || bad "the new report was not delivered"
[ -e "$PD/report.pending" ] && bad "report.pending stays" || ok

name="tracker failure: report.pending too; shadow mode never retries"
fresh "report = tracker" "commands = off"
jq '.issues = "x"' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
printf 'x\n' > "$PD/report-issue"
run "$NOW" tick
expect_eq "$(cut -d' ' -f1-3 "$PD/report.pending" 2>/dev/null)" "2026-11-16 tracker 1"
sed -i.bak 's/^mode = .*//' "$P/ai/autopilot.conf"; echo "mode = shadow" >> "$P/ai/autopilot.conf"
: > "$LOG"
run $((NOW + 900)) tick
expect_not "retry 1 of 3"
expect_eq "$(grep -c 'comments$' "$LOG" | tr -d ' ')" 0
expect_eq "$(cut -d' ' -f1-3 "$PD/report.pending" 2>/dev/null)" "2026-11-16 tracker 1"

name="webhook without REGENT_REPORT_WEBHOOK: a WARN, exit unchanged"
fresh "report = webhook"
: > "$S/env"
run "$NOW" tick
expect_code 11
expect_has "WARN report = webhook, but REGENT_REPORT_WEBHOOK is not set"

name="tracker: the report issue is created once (no opt-in label), then every report is a comment on it"
fresh "report = tracker"
night
run "$NOW" tick
expect_code 11
expect_has "INFO report issue created: #77"
expect_has "INFO report posted on #77"
expect_eq "$(jq -c '.created | map([.title, .labels])' "$STATE")" '[["Regent autopilot report",[]]]'
expect_eq "$(cat "$PD/report-issue")" 77
run $((NOW + 86400)) tick
expect_has "INFO report posted on #77"
expect_not "report issue created"
expect_eq "$(jq '.created | length' "$STATE")" 1
expect_eq "$(jq -c '[.comments[] | .key]' "$STATE")" '["77","77"]'
jq -r '.comments[0].body' "$STATE" | grep -q '^## Delivered' && ok || bad "the first comment is not the night's report"
name="tracker failure: logged, exit unchanged"
fresh "report = tracker" "commands = off"   # the comment commands would end the tick with 2 on the failed list
jq '.issues = "x"' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
printf 'x\n' > "$PD/report-issue"
run "$NOW" tick
expect_code 11
expect_has "WARN the report was not posted on the tracker"

name="jira (E17): the issue link https://<tracker.host>/browse/<KEY>, the reference the key itself (GitHub: #n)"
out=$("$BASH" -c '. "$1"; CFG_TRACKER=jira; CFG_TRACKER_HOST=acme.atlassian.net; _issue_md PROJ-12 "Fix login"; echo
  CFG_TRACKER=github; CFG_TRACKER_PROJECT=acme/app; _issue_md 7' _ "$AP" 2>&1)
[ "$out" = "[PROJ-12](https://acme.atlassian.net/browse/PROJ-12) Fix login
[#7](https://github.com/acme/app/issues/7)" ] && ok || bad "the jira issue link"

echo "autopilot-report.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
