#!/usr/bin/env bash
# Tests for the autopilot strip of scripts/dashboard.sh (docs/dashboard.md#autopilot): the "autopilot" object of data.js
# only with ai/autopilot.conf (<SDD directory>/autopilot.conf) (without it data.js stays byte for byte as it was), its fields from the autopilot home,
# the shadow plan, the kill switch, an invalid config, nothing in a snapshot, no tracker or claude call, nothing written
# to the autopilot home; and the page's render of a ticks.log line holding HTML (Node, when installed).
# Usage: bash scripts/tests/dashboard-autopilot.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
export REGENT_PRICING_FETCH=0 TZ=UTC
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
HERE=$(cd "$(dirname "$0")" && pwd)
DASH="$HERE/../dashboard.sh"
LIB="$HERE/../../templates/dashboard-lib.js"
T=$(mktemp -d "${TMPDIR:-/tmp}/dashboard-autopilot-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
P="$T/proj"
O="$T/out"
H="$T/aphome"
LF="$T/limits.json"
# 2026-11-23 12:00 UTC (a Monday): outside the default window 22:00-07:00, the next one opens at 22:00
NOW=1795435200
pass=0
fail=0
name=""
out=""
code=0

# a fake curl and claude that only leave a mark: the board never calls them
mkdir -p "$T/bin"
for b in curl claude; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls.log"\n' "$b" "$T" > "$T/bin/$b"; chmod +x "$T/bin/$b"; done

run() {
  out=$(cd "$P" && env HOME="$T/home" PATH="$T/bin:$PATH" REGENT_TRANSCRIPTS="$T/no-transcripts" REGENT_AUTOPILOT_HOME="$H" \
    REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_ENV="$T/autopilot.env" REGENT_AUTOPILOT_NOW="$NOW" "$@" "$BASH" "$DASH" --out "$O" 2>&1)
  code=$?
}
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
data_has() { grep -qF -- "$1" "$O/data.js" && ok || bad "missing from data.js: $1 — got: $(grep -o ',"autopilot".*' "$O/data.js" | sed 's/"ticks":\[.*\]\],/"ticks":[…],/')"; }
data_not() { if grep -qF -- "$1" "$O/data.js"; then bad "unexpected in data.js: $1"; else ok; fi; }
# the state of the autopilot home: every file with its checksum
home_sum() { (cd "$H" && find . -type f | sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done) | cksum; }

mkdir -p "$P/ai/changes/12-fix-login" "$P/ai/docs" "$T/home"
printf '| Status | Approved |\n| Type | bugfix |\n' > "$P/ai/changes/12-fix-login/proposal.md"
printf -- '- [x] T-01: a\n- [ ] T-02: b\n' > "$P/ai/changes/12-fix-login/tasks.md"
proj=$(basename "$P")
pd="$H/$proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
sd="$H/shadow/${pd##*/}"

name="no ai/autopilot.conf, an empty autopilot home: no autopilot in data.js"
run; expect_code 0
data_not '"autopilot"'
cp "$O/.body" "$T/body.before"

# --- the autopilot home: ticks.log, the ledger, the snapshot, a worktree --------------------------------------
mkdir -p "$pd/wt/12-fix-login"
{
  for i in $(seq 1 24); do printf '2026-11-23T10:%02d:00 %s TICK 10 phase=off picked=- step=- outcome=- spent=0.00 remaining=15.00 foreign=0 n=%d\n' "$i" "$proj" "$i"; done
  printf '2026-11-23T11:00:00 other-project TICK 0 phase=window picked=7 step=apply outcome=advanced spent=9.99 remaining=1.00 foreign=0\n'
  printf '2026-11-23T11:10:00 %s TICK 12 phase=window picked=- step=- outcome=- spent=0.00 remaining=0.00 foreign=0 <img src=x onerror=alert(1)>\n' "$proj"
  printf '2026-11-23T11:20:00 %s TICK 0 phase=window picked=12 step=apply outcome=advanced spent=1.25 remaining=12.00 foreign=0\n' "$proj"
} > "$H/ticks.log"
# the last 5 h: 1.25 + 2.00 (another project: the budgets are the machine's); the last 7 days: + 10.00; older: never
printf '%s\t%s\t12\tapply\t1.25\ts1\t1-1\n%s\tother\t7\tpropose\t2.00\ts2\t1-2\n%s\t%s\t9\tverify\t10.00\ts3\t1-3\n%s\t%s\t8\tpropose\t50.00\ts4\t1-4\n' \
  $((NOW - 2400)) "$proj" $((NOW - 7200)) $((NOW - 3 * 86400)) "$proj" $((NOW - 9 * 86400)) "$proj" > "$H/ledger.tsv"
printf '{"written":%s,"five_hour":{"used_percentage":42.5,"resets_at":%s},"seven_day":{"used_percentage":12,"resets_at":%s}}\n' \
  $((NOW - 300)) $((NOW + 5400)) $((NOW + 4 * 86400)) > "$LF"

name="no ai/autopilot.conf, a full autopilot home: data.js byte for byte as before"
run; expect_code 0
data_not '"autopilot"'
cmp -s "$O/.body" "$T/body.before" && ok || bad "the body of data.js changed without ai/autopilot.conf"

cat > "$P/ai/autopilot.conf" <<'EOF'
enabled = true
tracker = github
tracker.project = acme/app
allowed_authors = alice
budget.five_hour_usd = 15
budget.weekly_usd = 150
EOF
before=$(home_sum)
rm -f "$T/calls.log"
name="ai/autopilot.conf: the config, the window, the ledger against both budgets, the snapshot"
run; expect_code 0
data_has ',"autopilot":{"ok":true,"error":"","enabled":true,"autonomy":"spec","mode":"live","window":"22:00-07:00","days":"mon,tue,wed,thu,fri,sat,sun","outside":"off","phase":"off","wnext":[1795471200,1795503600]'
data_has '"budget":{"h5":3.25,"d7":13.25,"b5":15.00,"b7":150.00,"left":11.75,"reason":"ok","until":0}'
data_has '"snap":{"at":1795434900,"h5":42.5,"h5r":1795440600,"h5stop":85,"d7":12,"d7r":1795780800,"d7stop":80}'
data_has '"stop":null,"lock":null'
data_has '"wt":["12-fix-login"]'
data_has '"shadow":null}'

name="ticks.log: the last 20 lines of this project only, the time apart from the line"
data_has '"ticks":[["2026-11-23T10:07:00","TICK 10 phase=off'
data_not 'n=6"]'
data_not 'other-project'
data_not '9.99'
data_has '["2026-11-23T11:20:00","TICK 0 phase=window picked=12 step=apply outcome=advanced spent=1.25 remaining=12.00 foreign=0"]]'
n=$(grep -o ',"autopilot".*' "$O/data.js" | grep -o '\["2026-11-23T' | wc -l | tr -d ' ')
[ "$n" = 20 ] && ok || bad "$n ticks.log lines in data.js, expected 20"
name="ticks.log: a line holding HTML is data in data.js (a JSON string), escaped by the page"
data_has 'foreign=0 <img src=x onerror=alert(1)>"]'

name="read-only and offline: no tracker or claude call, nothing written to the autopilot home"
[ ! -f "$T/calls.log" ] && ok || bad "a fake was called: $(cat "$T/calls.log")"
[ "$(home_sum)" = "$before" ] && ok || bad "the autopilot home changed"

name="the page renders the strip: the HTML of a ticks.log line escaped"
if command -v node >/dev/null 2>&1; then
  out=$(node -e '
    const lib = require(process.argv[1]); let d;
    global.window = { regentActive: 1, regentBoard: (x) => { d = x; } }; global.location = {};
    require(process.argv[2]);
    const h = lib.autopilotStrip(d.autopilot, +process.argv[3], true, 0);
    if (h.includes("<img")) throw new Error("unescaped: " + h);
    if (!h.includes("&lt;img src=x onerror=alert(1)&gt;")) throw new Error("line missing: " + h);
    if (!h.includes("Waiting for the window") || !h.includes("opens at 22:00")) throw new Error("state: " + h);
    console.log("ok");' "$LIB" "$O/data.js" "$NOW" 2>&1)
  [ "$out" = ok ] && ok || bad "render"
else
  echo "SKIP  the render of the strip — Node not found"; ok
fi

name="the lock of a running tick and the kill switch"
mkdir -p "$pd/lock"; echo "host-a 4242 $((NOW - 120))" > "$pd/lock/owner"
printf 'stopped 2026-11-23 11:30 by /regent stop on issue 12 (alice)\tx\n' > "$H/STOP"
run; expect_code 0
data_has '"stop":"stopped 2026-11-23 11:30 by /regent stop on issue 12 (alice) x","lock":["host-a",1795435080]'
: > "$H/STOP"
run; data_has '"stop":"","lock"'
rm -rf "$H/STOP" "$pd/lock"

name="the budgets of the secrets file: only REGENT_BUDGET_*, an explicit environment wins"
printf 'REGENT_TRACKER_TOKEN=secret-token\nexport REGENT_BUDGET_FIVE_HOUR_USD="5"\nREGENT_BUDGET_WEEKLY_USD=40\n' > "$T/autopilot.env"
run; data_has '"b5":5.00,"b7":40.00,"left":1.75'
data_not 'secret-token'
run REGENT_BUDGET_WEEKLY_USD=12; data_has '"b5":5.00,"b7":12.00,"left":0.00,"reason":"budget-week","until":1795780800'
rm -f "$T/autopilot.env"

name="a limit-until in the future: the reason and its end"
echo $((NOW + 1800)) > "$H/limit-until"
run; data_has '"left":0.00,"reason":"limit-hit","until":1795437000'
rm -f "$H/limit-until"

name="the shadow plan: the last window of shadow.log, the next step per issue of state.tsv"
mkdir -p "$sd"
{
  printf '%s\t2026-11-21\t2026-11-21 22:00\tSHADOW 3 propose est=9.00\n' $((NOW - 170000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tPICK 14 propose est=4.00 remaining=15.00 size=M type=feature autonomy=mr max_size=M\n' $((NOW - 50000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tSHADOW 14 propose est=4.00\n' $((NOW - 50000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tTICK 0 phase=window picked=14 step=propose outcome=shadow spent=0.00 remaining=11.00 foreign=0\n' $((NOW - 50000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tPICK 14 apply est=1.50 remaining=11.00 tasks=1 size=S type=feature autonomy=mr max_size=M\n' $((NOW - 49000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tSHADOW 14 apply est=1.50\n' $((NOW - 49000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tTICK 0 phase=window picked=14 step=apply outcome=shadow spent=0.00 remaining=9.50 foreign=0\n' $((NOW - 49000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tPICK 15 propose est=8.00 remaining=9.50 size=L type=bugfix max_size=L\n' $((NOW - 48000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tSHADOW 15 propose est=8.00\n' $((NOW - 48000))
  printf '%s\t2026-11-22\t2026-11-22 22:00\tTICK 0 phase=window picked=15 step=propose outcome=shadow spent=0.00 remaining=1.50 foreign=0\n' $((NOW - 48000))
  for i in 1 2; do
    printf '%s\t2026-11-22\t2026-11-22 22:00\tBLOCK budget-5h remaining=0.00\n' $((NOW - 47000 + i))
    printf '%s\t2026-11-22\t2026-11-22 22:00\tTICK 12 phase=window picked=- step=- outcome=- spent=0.00 remaining=0.00 foreign=0\n' $((NOW - 47000 + i))
  done
} > "$sd/shadow.log"
printf '3\t3-old\tdeliver\t1.00\t1\n14\t14-add-export\tpropose\t4.00\t2\n14\t14-add-export\tapply\t1.50\t3\n15\t15-crash <b>\tpropose\t8.00\t4\n' > "$sd/state.tsv"
before=$(home_sum)
run; expect_code 0
data_has '"shadow":{"window":"2026-11-22 22:00","from":1795385200,"to":1795388202,"ticks":5,"steps":[["14","propose",4.00],["14","apply",1.50],["15","propose",8.00]],"est":13.50,"blocked":[["budget-5h",2]],"next":[["14","14-add-export","apply","task 2 of 2"],["15","15-crash <b>","spec-review",""]]}}'
data_not '"3-old"'
[ "$(home_sum)" = "$before" ] && ok || bad "the build wrote to the autopilot home"
if command -v node >/dev/null 2>&1; then
  out=$(node -e '
    const lib = require(process.argv[1]); let d;
    global.window = { regentActive: 1, regentBoard: (x) => { d = x; } }; global.location = {};
    require(process.argv[2]);
    const h = lib.autopilotStrip(d.autopilot, +process.argv[3], false, 0);
    if (!h.includes("Shadow plan for tonight") || !h.includes("15-crash &lt;b&gt;") || h.includes("15-crash <b>")) throw new Error(h);
    console.log("ok");' "$LIB" "$O/data.js" "$NOW" 2>&1)
  [ "$out" = ok ] && ok || bad "the shadow plan in the strip"
fi
name="the shadow plan: the size of the issue's last PICK line sets the tasks, then verify"
printf '16\t16-x\tapply\t1.50\t5\n' >> "$sd/state.tsv"
printf '%s\t2026-11-22\t2026-11-22 22:00\tPICK 16 apply est=1.50 remaining=9.00 size=M type=feature autonomy=spec max_size=M\n' $((NOW - 46000)) >> "$sd/shadow.log"
printf '17\t17-y\tapply\t1.50\t6\n17\t17-y\tapply\t1.50\t7\n' >> "$sd/state.tsv"
printf '%s\t2026-11-22\t2026-11-22 22:00\tPICK 17 apply est=1.50 remaining=9.00 size=S type=feature autonomy=spec max_size=M\n' $((NOW - 45000)) >> "$sd/shadow.log"
run; data_has '["16","16-x","apply","task 2 of 6"]'
data_has '["17","17-y","verify",""]'
rm -rf "$H/shadow"

name="an invalid ai/autopilot.conf: ok false with the first ERROR line, the ticks still shown"
printf 'mode = maybe\n' >> "$P/ai/autopilot.conf"
run; expect_code 0
data_has "\"autopilot\":{\"ok\":false,\"error\":\"ERROR ai/autopilot.conf:7 mode: 'maybe' is not one of live | shadow\""
data_has '"budget":null,"snap":null,"wt":["12-fix-login"],"ticks":[["2026-11-23T10:07:00"'
sed -i.bak '$d' "$P/ai/autopilot.conf" && rm -f "$P/ai/autopilot.conf.bak"

name="human.tsv: the rows reach data.js (\"human\"); an https url only; a row of archive.parked; no tracker call"
rm -f "$T/calls.log"
printf '#regent-human\t1\t%s\t%s\t1\nneeds-human\t7\tapply\t1795000000\tWhy "7"\tanswer it\thttps://git.invalid/acme/app/issues/7\tTitle <b>seven</b>\nfailed\t8\tapply\t1795000100\tboom\tretry\tjavascript:alert(1)\tEight\narchive-review\t9-x\tarchive\t1795000200\tthe archive MR is open\treview and merge the archive MR\thttps://git.invalid/acme/app/pull/3\tdocs: archive 9-x\n' "$NOW" "$NOW" > "$pd/human.tsv"
printf '5-old\t1795000300\tfailed\tbroke\t5\n' > "$pd/archive.parked"
run; expect_code 0
data_has ',"human":{"at":'
data_has '"idle":1,"items":[["needs-human","7","apply",1795000000,"Why \"7\"","answer it","https://git.invalid/acme/app/issues/7","Title <b>seven</b>"]'
data_has '["failed","8","apply",1795000100,"boom","retry","","Eight"]'
data_has '["archive-review","9-x","archive",1795000200,"the archive MR is open","review and merge the archive MR","https://git.invalid/acme/app/pull/3","docs: archive 9-x"]'
data_has '["archive","5-old","archive",1795000300,"broke","'
[ ! -f "$T/calls.log" ] && ok || bad "a fake was called: $(cat "$T/calls.log")"
name="human.tsv: a hook build reads it too, writes nothing to the autopilot home"
before_h=$(home_sum)
out=$(cd "$P" && env HOME="$T/home" PATH="$T/bin:$PATH" REGENT_TRANSCRIPTS="$T/no-transcripts" REGENT_AUTOPILOT_HOME="$H" \
  REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" "$DASH" --out "$T/out-hook2" --hook turn 2>&1); code=$?
expect_code 0
grep -qF ',"human":{"at":' "$T/out-hook2/data.js" && ok || bad "no human after a hook build"
[ "$(home_sum)" = "$before_h" ] && ok || bad "the autopilot home changed"
[ ! -f "$T/calls.log" ] && ok || bad "a fake was called: $(cat "$T/calls.log")"
name="human.tsv: a file that is not one (no header) gives no human key"
printf 'garbage\n' > "$pd/human.tsv"; rm -f "$pd/archive.parked"
run; expect_code 0
data_not '"human"'
rm -f "$pd/human.tsv"

name="status's state line and the strip's label are one rule: three homes (idle with something waiting; working with a count; the window open with things in review)"
if command -v node >/dev/null 2>&1; then
  AP="$HERE/../autopilot.sh"
  # cross <now> <label>: the build of this home read by autopilotState, against the state line of `status`
  cross() {
    local at=$1 want=$2 n s
    NOW=$at; run; expect_code 0
    s=$(cd "$P" && env HOME="$T/home" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_ENV="$T/autopilot.env" \
      REGENT_AUTOPILOT_NOW="$at" "$BASH" "$AP" status 2>&1 | sed -n 's/^state: //p')
    n=$(node -e '
      const lib = require(process.argv[1]); let d;
      global.window = { regentActive: 1, regentBoard: (x) => { d = x; } }; global.location = {};
      require(process.argv[2]);
      const st = lib.autopilotState(d.autopilot, +process.argv[3], 0);
      console.log(st.label + " — " + st.detail);' "$LIB" "$O/data.js" "$at" 2>&1)
    out="board: $n
status: $s"
    [ "$n" = "$s" ] && ok || bad "the board and status disagree"
    case "$s" in "$want"*) ok ;; *) bad "state '$s' does not start with '$want'" ;; esac
  }
  NOW0=$NOW
  printf '#regent-human\t1\t%s\t%s\t1\nneeds-human\t7\tapply\t1795000000\tWhy\tanswer it\thttps://git.invalid/acme/app/issues/7\tSeven\n' "$NOW0" "$NOW0" > "$pd/human.tsv"
  rm -f "$pd/archive.parked"
  cross "$NOW0" "Waiting for you · 1 — nothing else to run"
  printf '#regent-human\t1\t%s\t%s\t0\nneeds-human\t7\tapply\t1795000000\tWhy\tanswer it\thttps://git.invalid/acme/app/issues/7\tSeven\n' "$NOW0" "$NOW0" > "$pd/human.tsv"
  cross "$((NOW0 + 39600))" "Working — one step per tick while the window is open · 1 waiting for you"
  printf '#regent-human\t1\t%s\t%s\t1\nneeds-human\t7\tapply\t1795000000\tWhy\tanswer it\t-\tSeven\nfailed\t8\tverify\t1795000100\tboom\tretry\t-\tEight\nreview\t4\t-\t1795000200\t-\treview\t-\tPing\n' "$NOW0" "$NOW0" > "$pd/human.tsv"
  cross "$((NOW0 + 39600))" "Waiting for you · 2 — nothing else to run · 1 in review"
  rm -f "$pd/human.tsv"
  NOW=$NOW0
else
  echo "SKIP  the cross-check of status and the strip — Node not found"; ok
fi

name="a snapshot (--export) carries no autopilot"
out=$(cd "$P" && env HOME="$T/home" PATH="$T/bin:$PATH" REGENT_TRANSCRIPTS="$T/no-transcripts" REGENT_AUTOPILOT_HOME="$H" \
  REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" "$DASH" --out "$O" --export "$T/snap.html" 2>&1); code=$?
expect_code 0
if grep -qF ',"autopilot":{' "$T/snap.html"; then bad "autopilot in the snapshot"; else ok; fi

name="a hook build (quick) shows it too"
out=$(cd "$P" && env HOME="$T/home" PATH="$T/bin:$PATH" REGENT_TRANSCRIPTS="$T/no-transcripts" REGENT_AUTOPILOT_HOME="$H" \
  REGENT_LIMITS_FILE="$LF" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" "$DASH" --out "$T/out-hook" --hook turn 2>&1); code=$?
expect_code 0
grep -qF ',"autopilot":{"ok":true' "$T/out-hook/data.js" && ok || bad "no autopilot after a hook build"

name="the expiring weekly window: the stop in force and d7x inside schedule.window only"
cp "$LF" "$T/limits.keep"; cp "$P/ai/autopilot.conf" "$T/conf.keep"
printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s},"seven_day":{"used_percentage":90,"resets_at":%s}}\n' \
  $((NOW - 60)) $((NOW + 5400)) $((NOW + 3600)) > "$LF"
printf '%s\n' "enabled = true" "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" "limits.weekly_expire = step" > "$P/ai/autopilot.conf"
run; expect_code 0
data_has '"d7stop":80}'
data_has '"reason":"weekly"'
echo "schedule.window = 10:00-14:00" >> "$P/ai/autopilot.conf"
run; expect_code 0
data_has '"d7stop":99,"d7x":"step"}'
data_has '"reason":"ok"'
mv "$T/limits.keep" "$LF"; mv "$T/conf.keep" "$P/ai/autopilot.conf"

name="ai/autopilot.conf removed again: data.js as before it existed"
rm -f "$P/ai/autopilot.conf"
run; expect_code 0
cmp -s "$O/.body" "$T/body.before" && ok || bad "the body of data.js differs from the build before ai/autopilot.conf"
[ ! -f "$T/calls.log" ] && ok || bad "a fake was called: $(cat "$T/calls.log")"

name="SDD directory sdd (.claude/regent.conf): the strip reads sdd/autopilot.conf and names it; ai/autopilot.conf there is no config"
P0=$P; P="$T/proj-sdd"
mkdir -p "$P/.claude" "$P/sdd/docs" "$P/ai"; printf 'dir=sdd\n' > "$P/.claude/regent.conf"
printf 'enabled = true\n' > "$P/ai/autopilot.conf"
run; expect_code 0
data_not '"autopilot"'
printf 'enabled = false\ntracker = github\ntracker.project = acme/app\nallowed_authors = alice\n' > "$P/sdd/autopilot.conf"
run; expect_code 0
data_has ',"autopilot":{"ok":true,"error":"","enabled":false,'
data_has '"shadow":null,"conf":"sdd/autopilot.conf"}'
printf 'mode = maybe\n' >> "$P/sdd/autopilot.conf"
run; expect_code 0
data_has "\"autopilot\":{\"ok\":false,\"error\":\"ERROR sdd/autopilot.conf:5 mode: 'maybe' is not one of live | shadow\""
P=$P0
[ ! -f "$T/calls.log" ] && ok || bad "a fake was called: $(cat "$T/calls.log")"

echo "dashboard-autopilot tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
