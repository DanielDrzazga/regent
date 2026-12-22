#!/usr/bin/env bash
# Tests for scripts/autopilot/insights.sh — `autopilot.sh insights` on a ledger, a tick log, reports and streams with
# known numbers: both periods, the first verdict, the rounds, the stops and their wait, the denied calls, another
# project on the host, no data, a wrong --since, nothing written.
#
# Usage: bash scripts/tests/autopilot-insights.test.sh

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-insights-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
export TZ=UTC HOME="$T/home"; mkdir -p "$HOME" "$T/tmp"
pass=0; fail=0; out=""; code=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; }
has() { case "$out" in *"$1"*) ok ;; *) bad "missing: $1"; printf '%s\n' "$out" | sed 's/^/      /' ;; esac; }
hasnt() { case "$out" in *"$1"*) bad "unexpected: $1" ;; *) ok ;; esac; }

P="$T/app"; mkdir -p "$P/ai/docs"; git init -q "$P"
printf 'enabled = true\ntracker = github\ntracker.project = acme/app\n' > "$P/ai/autopilot.conf"
H="$T/aphome"; D="$H/app-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"; mkdir -p "$H"
NOW=1794830400   # 2026-11-16 12:00 UTC
run() { out=$(cd "$P" && TMPDIR="$T/tmp" REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW=$NOW "$BASH" "$AP" insights "$@" 2>&1); code=$?; }

name="no data: one sentence, exit 0"
run; [ "$code" = 0 ] && ok || bad "exit $code"
[ "$out" = "No autopilot session of app on this host yet." ] && ok || bad "$out"

# h <hours before NOW>: the epoch; i <hours>: the local ISO time
h() { echo $((NOW - $1 * 3600)); }
i() { date -d "@$(h "$1")" '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date -r "$(h "$1")" '+%Y-%m-%dT%H:%M:%S'; }
# s <hours> <key> <step> <usd> <outcome> [project]: one session — its ledger line, its PICK (15 min earlier) and TICK
s() {
  local p=${6:-app}
  printf '%s\t%s\t%s\t%s\t%s\tsid\ttick\n' "$(h "$1")" "$p" "$2" "$3" "$4" >> "$H/ledger.tsv"
  echo "$(i "$1" | sed 's/T\(..\):00:00/T\1:00:00/') $p PICK $2 $3 est=1.00" >> "$T/ticks"
  echo "$(i "$1" | sed 's/T\(..\):00:00/T\1:30:00/') $p TICK 0 phase=window picked=$2 step=$3 outcome=$5 spent=$4 remaining=9 foreign=0" >> "$T/ticks"
}
mr() { echo "$(i "$1" | sed 's/T\(..\):00:00/T\1:20:00/') ${3:-app} MR $2 ready https://x/$2" >> "$T/ticks"; }
report() { mkdir -p "$D/$1"; printf '%s\n' "$4" > "$D/$1/$2-$(( $(h "$3") + 1200 )).report.md"; }

# before (days 8-14): issue 1 passes at the first verify and is delivered
s 300 1 propose 2.00 advanced; s 299 1 apply 3.00 advanced; s 298 1 verify 1.00 advanced; s 297 1 archive 0.50 deliver; mr 297 1
# this period: issue 2 fails twice (a verdict, then a question), is delivered after round 3, and again after a rework
s 100 2 propose 2.00 advanced; s 99 2 apply 4.00 advanced; s 98 2 verify 3.00 advanced
s 97 2 apply 1.00 advanced; s 96 2 verify 2.00 needs-human; s 90 2 apply 1.00 advanced; s 89 2 verify 1.00 advanced
s 88 2 archive 1.00 deliver; mr 88 2
s 50 2 rework 0.50 advanced; s 49 2 archive 0.50 deliver; mr 49 2
# issue 3: parked for tools, still waiting; its first verify has no step after it. Issue 4: parks without a report
s 40 3 apply 1.00 advanced; s 39 3 verify 1.00 advanced
s 30 5 apply 1.00 needs-human
s 20 4 rework 0.00 needs-human; s 10 4 rework 0.20 advanced
# the probe, another project with the same key, older than both periods, a pruned line
printf '%s\tapp\t-\tprobe\t0.01\tsid\ttick\n' "$(h 5)" >> "$H/ledger.tsv"
s 60 2 verify 50.00 needs-human other; mr 60 9 other
s 700 7 verify 9.00 advanced
printf '%s\tapp\t6\tpruned\t99.000000\t-\t-\n' "$(h 90)" >> "$H/ledger.tsv"
sort "$T/ticks" > "$H/ticks.log"
report done/2-add-ping-1 verify 96 '## NEEDS HUMAN
1. Which route?'
report wt/5-add-pong/.autopilot apply 30 'Regent autopilot: `apply` needed tools outside `allowed_tools` in ai/autopilot.conf (denied):'
den() { # <file> <command…>: a stream with one denied Bash call per command
  local f=$1 n=0 c; shift
  for c in "$@"; do n=$((n + 1))
    jq -cn --arg c "$c" --arg id "t$n" '{type: "assistant", message: {content: [{type: "tool_use", id: $id, name: "Bash", input: {command: $c}}]}}, {type: "system", subtype: "permission_denied", tool_name: "Bash", tool_use_id: $id}'
  done >> "$f"
}
den "$D/wt/5-add-pong/.autopilot/apply-$(h 30).jsonl" "cd /x && cat a b" "cat c; ls" "npm test -- a" "cd app && CI=1 npm test | tail"
den "$D/done/2-add-ping-1/verify-$(h 298).jsonl" "git diff a b"

name="both periods, exact numbers"
find "$H" "$P" -type f | sort | xargs cksum > "$T/before.sum"
run; [ "$code" = 0 ] && ok || bad "exit $code"
has "# Regent autopilot insights — app"
has "2026-11-09 → 2026-11-16, next to the same length of time before it (from 2026-11-02)"
has "Older sessions are pruned"
hasnt "not covered whole"
has "| Issues delivered | 1 | 1 |"
has "| Cost per delivered issue | \$15.00 | \$6.50 |"
has "| First session → delivery, median | 12 h | 3 h |"
has "| First verify passed | 0 of 1 (0 %) · 1 open | 1 of 1 (100 %) |"
has "| Spend | \$19.21 | \$6.50 |"
has "| Stops for a person | 3 | 0 |"
has "| \`verify\` | 4 | \$7.00 | 36 % | \$1.00 | 15 % |"
has "| \`probe\` | 1 | \$0.01 | 0 % | \$0.00 | 0 % |"
has "| 1 | 2 | \$4.00 | 1 | \$1.00 |"; has "| 2 | 1 | \$2.00 | 0 | \$0.00 |"; has "| 3 | 1 | \$1.00 | 0 | \$0.00 |"
has "| question | 1 | 6 h | 0 | — |"
has "| tools | 1 | — | 0 | — |"
has "| rework | 1 | 10 h | 0 | — |"
has " · 1 waiting |"
has "4 in this period, 2 of them plain reads; 1 before, 1 plain reads."
has "| \`cat\` | 2 | 0 |"; has "| \`npm test\` | 2 | 0 |"; hasnt "\`git diff\`"

name="read-only: no file changed, the temporary directory is gone"
find "$H" "$P" -type f | sort | xargs cksum > "$T/after.sum"
cmp -s "$T/before.sum" "$T/after.sum" && ok || bad "files changed: $(diff "$T/before.sum" "$T/after.sum")"
[ -z "$(ls -A "$T/tmp")" ] && ok || bad "left: $(ls -A "$T/tmp")"

name="--since: the period from that day, a period before without data shown as such"
run --since 2026-11-15; has "2026-11-15 → 2026-11-16"; has "| Issues delivered | 0 | 0 |"; has "| Stops for a person | 2 | 0 |"
run --since 2026-10-01; has "Nothing before this period."; has "| Issues delivered | 2 | — |"
name="the period before older than the data"
run --since 2026-10-28; has "The period before is **not covered whole**"

name="--since: not a date, no such day, the future → exit 2"
for d in yesterday 2026-02-31 2027-01-01; do run --since "$d"; [ "$code" = 2 ] && ok || bad "$d: exit $code"; has "ERROR --since $d"; done

echo "autopilot-insights.test.sh: $pass passed, $fail failed"
[ "$fail" = 0 ]
