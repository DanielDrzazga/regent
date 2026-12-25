#!/usr/bin/env bash
# Tests for scripts/autopilot.sh (doctor, tick gate, status, stop/resume) and scripts/autopilot/config.sh —
# a fixture project in a temp directory, a fake `claude` first on PATH, no network.
# Usage: bash scripts/tests/autopilot-config.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
CONFIG="$HERE/../autopilot/config.sh"
TEMPLATE="$HERE/../../templates/autopilot.conf.template"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-config-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
P="$T/proj"
H="$T/home"
ENVF="$T/autopilot.env"
export GIT_CONFIG_NOSYSTEM=1      # the machine's system git config (a keychain helper) would reach doctor's helper check
pass=0
fail=0
name=""
out=""
code=0

# every time is UTC; Monday 2026-11-16 00:00 UTC
export TZ=UTC
MON=1794787200
at() { echo $(( MON + $1 * 86400 + $2 * 3600 + $3 * 60 )); }   # at <day offset> <hour> <minute>

mkdir -p "$P/ai/docs" "$T/bin" "$T/userhome"
echo "# Architecture" > "$P/ai/docs/architecture.md"
# fake claude: `--version` prints $FAKE_CLAUDE_VERSION (default a current one), anything else "fake claude"
cat > "$T/bin/claude" <<'EOF'
#!/bin/sh
if [ "${1:-}" = --version ]; then echo "${FAKE_CLAUDE_VERSION:-2.1.323 (Claude Code)}"; exit 0; fi
echo "fake claude"
EOF
chmod +x "$T/bin/claude"
# fake curl: an empty tracker (every call answers [] with HTTP 200) — a tick past the gate finds nothing runnable;
# Jira (E17): /myself → accountId acc-bot (cloud) / name regent-bot (dc), an empty search, createmeta's issue types →
# $FAKE_JIRA_TYPES (default Task, Bug; FAKE_JIRA_TYPES_STATUS=403 → refused);
# Jira: the project's statuses → To Do, In Progress, Code Review; Trello: the board's lists → $FAKE_TRELLO_LISTS (default To Do, In Progress, Done; FAKE_TRELLO_LISTS_STATUS=401 →
# refused), /members/me → regent-bot; GitLab: the project's labels → $FAKE_GITLAB_LABELS (default To Do, Doing,
# workflow::review); GitHub: POST /graphql (the Projects query) → $FAKE_GH_PROJECT (default project PVT_1 with the
# single-select field Status: Todo, In Progress, Done);
# the doctor's calls: /user → $FAKE_LOGIN (default regent-bot), the base branch's rules → $FAKE_RULES
# (default a pull_request rule), /branches/<b> → protected $FAKE_PROTECTED (default false), GitLab's can_push $FAKE_CAN_PUSH (default true); FAKE_STATUS=403 for the
# rules and the branch → unknown; the issues list → $FAKE_ISSUES (default []), FAKE_LIST_STATUS=403 → refused
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
out=/dev/stdout; w=""
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift ;; -w) w=$2; shift ;; esac; shift; done
url=$(sed -n 's/^url = "\(.*\)"$/\1/p')
[ -z "${FAKE_CURL_LOG:-}" ] || echo "CALL $url" >> "$FAKE_CURL_LOG"
st=200
case "$url" in
  */rest/api/[23]/myself) printf '{"accountId":"acc-bot","name":"regent-bot"}' > "$out" ;;
  */rest/api/3/search/jql\?*|*/rest/api/2/search\?*) printf '{"issues":[],"isLast":true,"startAt":0,"maxResults":50,"total":0}' > "$out" ;;
  */issue/createmeta/*/issuetypes) st=${FAKE_JIRA_TYPES_STATUS:-200}; r=${FAKE_JIRA_TYPES:-}
    [ -n "$r" ] || r='{"issueTypes":[{"name":"Task"},{"name":"Bug"}]}'; printf '%s' "$r" > "$out" ;;
  */project/*/statuses) printf '[{"name":"Task","statuses":[{"id":"1","name":"To Do"},{"id":"3","name":"In Progress"},{"id":"4","name":"Code Review"}]}]' > "$out" ;;
  */boards/*/lists\?*) st=${FAKE_TRELLO_LISTS_STATUS:-200}; r=${FAKE_TRELLO_LISTS:-}
    [ -n "$r" ] || r='[{"id":"l1","name":"To Do"},{"id":"l2","name":"In Progress"},{"id":"l3","name":"Done"}]'; printf '%s' "$r" > "$out" ;;
  */projects/*/labels\?*) r=${FAKE_GITLAB_LABELS:-}
    [ -n "$r" ] || r='[{"id":11,"name":"To Do"},{"id":12,"name":"Doing"},{"id":13,"name":"workflow::review"}]'; printf '%s' "$r" > "$out" ;;
  */members/me\?*) printf '{"username":"regent-bot"}' > "$out" ;;
  */graphql) r=${FAKE_GH_PROJECT:-}
    [ -n "$r" ] || r='{"data":{"owner":{"projectV2":{"id":"PVT_1","field":{"id":"F1","name":"Status","options":[{"id":"o1","name":"Todo"},{"id":"o2","name":"In Progress"},{"id":"o3","name":"Done"}]}}}}}'
    printf '%s' "$r" > "$out" ;;
  */user) printf '{"login":"%s","username":"%s"}' "${FAKE_LOGIN:-regent-bot}" "${FAKE_LOGIN:-regent-bot}" > "$out" ;;
  */rules/branches/*) st=${FAKE_STATUS:-200}; r=${FAKE_RULES:-}; [ -n "$r" ] || r='[{"type":"pull_request"}]'; printf "%s" "$r" > "$out" ;;
  */branches/*) st=${FAKE_STATUS:-200}; printf '{"protected":%s,"can_push":%s}' "${FAKE_PROTECTED:-false}" "${FAKE_CAN_PUSH:-true}" > "$out" ;;
  */issues\?*) st=${FAKE_LIST_STATUS:-200}; if [ "$st" = 200 ]; then printf '%s' "${FAKE_ISSUES:-[]}" > "$out"; else echo '{"message":"Resource not accessible by personal access token"}' > "$out"; fi ;;
  *) echo '[]' > "$out" ;;
esac
[ -n "$w" ] && printf '%s' "$st"
[ "$st" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"

# run <now-epoch> <command…>: autopilot.sh in the project, isolated HOME, state and env file. A tick gets a
# tracker (appended after the test's own lines, so their line numbers stay) and a token for the fake curl
run() {
  local now=$1 tok=""; shift
  if [ "${1:-}" = tick ] && [ -f "$P/ai/autopilot.conf" ] && ! grep -q '^tracker' "$P/ai/autopilot.conf"; then
    printf '%s\n' "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" >> "$P/ai/autopilot.conf"
  fi
  [ "${1:-}" = tick ] && tok=test-token
  out=$(cd "$P" && env -u REGENT_TRACKER_TOKEN -u REGENT_TRELLO_KEY HOME="$T/userhome" XDG_CONFIG_HOME="$T/userhome/.config" PATH="$T/bin:$PATH" \
    ${tok:+REGENT_TRACKER_TOKEN=$tok} REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$ENVF" REGENT_AUTOPILOT_NOW="$now" "$BASH" "$AP" "$@" 2>&1)
  code=$?
}
# load: source config.sh in the project, config_load, then config_dump
load() {
  out=$(cd "$P" && HOME="$T/userhome" "$BASH" -c '. "$1"; config_load || exit 1; config_dump' _ "$CONFIG" 2>&1)
  code=$?
}
conf() { printf '%s\n' "$@" > "$P/ai/autopilot.conf"; }
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
LOCK="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)/lock"

# --- config ----------------------------------------------------------------------------------------------
name="defaults: an empty config takes the template's values"
conf "# nothing set"
load; expect_code 0
expect_has "enabled = false"
expect_has "autonomy = spec"
expect_has "tracker = gitlab"
expect_has "schedule.window = 22:00-07:00"
expect_has "schedule.days = mon,tue,wed,thu,fri,sat,sun"
expect_has "schedule.outside = off"
expect_has "limits.five_hour_stop_outside = 40"
expect_has "limits.snapshot_max_age = 900"
expect_has "budget.per_step_usd = 8"
expect_has "branch_prefix = regent/"
expect_has "allowed_tools = Read,Write,Edit,Grep,Glob,Task,Bash(make:*),Bash(git:*),Bash(npm:*),Bash(ls:*),Bash(cat:*),Bash(wc:*),Bash(head:*),Bash(tail:*),Bash(grep:*),Bash(sort:*),Bash(diff:*),Bash(mkdir:*)"
expect_has "model = "
defaults=$out

name="defaults: the template loads clean and equals the defaults"
cp "$TEMPLATE" "$P/ai/autopilot.conf"
load; expect_code 0
[ "$out" = "$defaults" ] && ok || bad "template values differ from config.sh defaults"
tkeys=$(sed -n 's/^\([a-z][A-Za-z0-9_.]*\) *=.*/\1/p' "$TEMPLATE" | sort)
dkeys=$(printf '%s\n' "$defaults" | sed 's/ = .*//' | sort)
[ "$tkeys" = "$dkeys" ] && ok || bad "template keys differ from config.sh keys"

name="model routing (E15): the 16 keys default empty; effort takes a value of claude's --effort"
conf "# nothing set"
load; expect_code 0
for k in model.S model.M model.L model.propose model.apply model.verify model.rework model.archive \
         effort.S effort.M effort.L effort.propose effort.apply effort.verify effort.rework effort.archive; do
  printf '%s\n' "$out" | grep -qx -- "$k = " && ok || bad "$k not empty by default"
done
conf "effort.S = turbo"
load; expect_code 1
expect_has "ERROR ai/autopilot.conf:1 effort.S: 'turbo' is not one of low | medium | high | xhigh | max"
conf "effort = high"
load; expect_code 0
expect_has "effort = high"
conf "effort = hgh"
load; expect_code 1
expect_has "effort: 'hgh' is not one of low | medium | high | xhigh | max"
conf "model.S = sonnet" "model.verify = opus" "effort.M = low" "effort.rework = xhigh" "effort.L = max" "effort.apply = medium"
load; expect_code 0
expect_has "model.S = sonnet"
expect_has "effort.rework = xhigh"
conf "model.XL = sonnet"
load; expect_code 1
expect_has "unknown key 'model.XL'"

name="archive (in-mr): off | mr | in-mr — in-mr is valid, a near miss is an ERROR naming the three"
conf "archive = in-mr"
load; expect_code 0
expect_has "archive = in-mr"
conf "archive = inmr"
load; expect_code 1
expect_has "ERROR ai/autopilot.conf:1 archive: 'inmr' is not one of off | mr | in-mr"

name="jira keys (E17): the two keys and their defaults; jira.api outside cloud | dc and an empty issue type → ERROR"
conf "# nothing set"
load; expect_code 0
for kv in "jira.api = cloud" "jira.issue_type = Task"; do
  printf '%s\n' "$out" | grep -qxF -- "$kv" && ok || bad "default missing: $kv"
done
conf "jira.api = server"
load; expect_code 1
expect_has "ERROR ai/autopilot.conf:1 jira.api: 'server' is not one of cloud | dc"
conf "jira.issue_type ="
load; expect_code 1
expect_has "jira.issue_type: must not be empty"
conf "tracker = jira" "tracker.host = acme.atlassian.net" "tracker.project = PROJ" "jira.api = dc" "status.parked = Blocked"
load; expect_code 0
expect_has "status.parked = Blocked"
conf "jira.transition.parked = Blocked" "trello.list.todo = x"
load; expect_code 1
expect_has "unknown key 'jira.transition.parked'"
expect_has "unknown key 'trello.list.todo'"
name="status keys: the defaults (spaces and commas kept); off and empty accepted; an empty item → ERROR"
conf "# nothing set"
load; expect_code 0
for kv in "status.todo = " "status.working = Doing,In Progress" "status.review = Review,In Review,Code Review" \
          "status.parked = Blocked,On Hold"; do
  printf '%s\n' "$out" | grep -qxF -- "$kv" && ok || bad "default missing: $kv"
done
conf "status.working = off" "status.review = lst123 , Waiting for QA  # a comment" "status.parked =" "status.todo = Inbox"
load; expect_code 0
expect_has "status.working = off"
expect_has "status.review = lst123 , Waiting for QA"
printf '%s\n' "$out" | grep -qxF "status.parked = " && ok || bad "status.parked not empty"
expect_has "status.todo = Inbox"
conf "status.parked = Blocked,,On Hold"
load; expect_code 1
expect_has "ERROR ai/autopilot.conf:1 status.parked: an empty item in the list of candidates"
name="type and priority keys: the defaults; spaces kept, off and empty accepted; the type lines' order is AP_TYPE_ORDER"
conf "# nothing set"
load; expect_code 0
for kv in "type.bugfix = bug" "type.feature = " "type.refactor = refactor" "priority = priority:high,priority:medium,priority:low"; do
  printf '%s\n' "$out" | grep -qxF -- "$kv" && ok || bad "default missing: $kv"
done
conf "type.refactor = refactor" "type.feature = New Feature , Story" "type.bugfix = off" "priority = Highest,High,Medium,Low,Lowest"
load; expect_code 0
expect_has "type.feature = New Feature , Story"
expect_has "type.bugfix = off"
expect_has "priority = Highest,High,Medium,Low,Lowest"
out=$(cd "$P" && "$BASH" -c '. "$1"; config_load >/dev/null && printf "%s" "$AP_TYPE_ORDER"' _ "$HERE/../autopilot/config.sh" 2>&1)
[ "$out" = "refactor,feature,bugfix" ] && ok || bad "AP_TYPE_ORDER $out"
conf "type.feature = story"
out=$(cd "$P" && "$BASH" -c '. "$1"; config_load >/dev/null && printf "%s" "$AP_TYPE_ORDER"' _ "$HERE/../autopilot/config.sh" 2>&1)
[ "$out" = "feature,bugfix,refactor" ] && ok || bad "AP_TYPE_ORDER $out"
name="github keys: github.project empty by default, its three forms (and a view, a trailing /); another form → ERROR; github.status_field not empty"
conf "# nothing set"
load; expect_code 0
for kv in "github.project = " "github.status_field = Status"; do
  printf '%s\n' "$out" | grep -qxF -- "$kv" && ok || bad "default missing: $kv"
done
for v in orgs/acme/5 users/alice-b/12 https://github.com/orgs/acme/projects/5 https://github.com/users/alice/projects/3/views/2 \
         https://github.com/orgs/acme/projects/5/; do
  conf "github.project = $v"
  load; expect_code 0; expect_has "github.project = $v"
done
for v in acme/5 orgs/acme orgs/acme/0 orgs/acme/x5 teams/acme/5 http://github.com/orgs/acme/projects/5 \
         https://github.com/acme/app/projects/5 https://example.com/orgs/acme/projects/5 "orgs/ac me/5"; do
  conf "github.project = $v"
  load; expect_code 1; expect_has "ERROR ai/autopilot.conf:1 github.project: '$v' is not a GitHub project"
done
conf "github.status_field ="
load; expect_code 1; expect_has "ERROR ai/autopilot.conf:1 github.status_field: must not be empty"
conf "github.status_field = Stage name"
load; expect_code 0; expect_has "github.status_field = Stage name"
name="tracker_mrs (E17): 0 on github and gitlab, 1 on trello and jira; tracker_name"
out=$("$BASH" -c '. "$1"; for t in github gitlab trello jira; do CFG_TRACKER=$t; if tracker_mrs; then printf "%s:mrs:%s " $t "$(tracker_name)"; else printf "%s:none:%s " $t "$(tracker_name)"; fi; done' _ "$CONFIG")
[ "$out" = "github:mrs:GitHub gitlab:mrs:GitLab trello:none:Trello jira:none:Jira " ] && ok || bad "tracker_mrs / tracker_name"

name="variables: CFG_<KEY>, inline comments, a value with # and spaces"
conf "autonomy = mr   # comment" "tracker.host = git.example.com" "label = regent#1" "setup_cmd = npm ci" \
  "schedule.days = mon, tue"
out=$(cd "$P" && "$BASH" -c '. "$1"; config_load || exit 1
  printf "%s|%s|%s|%s|%s|%s\n" "$CFG_AUTONOMY" "$CFG_TRACKER_HOST" "$CFG_LABEL" "$CFG_SETUP_CMD" "$CFG_SCHEDULE_DAYS" "$CFG_LIMITS_FIVE_HOUR_STOP"' _ "$CONFIG" 2>&1)
code=$?
expect_code 0
expect_has "mr|git.example.com|regent#1|npm ci|mon,tue|85"

# validate <line> <expected error text>: the bad line is line 3 of the file
validate() {
  name="validation: $1"
  conf "# autopilot" "label = regent" "$1"
  run "$(at 0 23 0)" tick; expect_code 2
  expect_has "ERROR ai/autopilot.conf:3 $2"
  expect_not "gate passed"
}
validate "bogus = 1"                    "unknown key 'bogus'"
validate "this line has no equals"      "malformed line"
validate "Bad Key = 1"                  "malformed key"
validate "autonomy = full"              "autonomy: 'full' is not one of spec | mr"
validate "tracker = linear"             "tracker: 'linear' is not one of github | gitlab | trello | jira"
validate "schedule.outside = maybe"     "schedule.outside: 'maybe' is not one of off | reduced"
validate "max_size = XL"                "max_size: 'XL' is not one of S | M | L"
validate "idle.chores = stale,lint"     "idle.chores: 'lint' is not an idle chore (stale, dependency-update)"
validate "split = maybe"                "split: 'maybe' is not one of off | propose | auto"
validate "max_size.bugfix = XL"         "max_size.bugfix: 'XL' is not S, M or L"
validate "max_size.chore = S"           "max_size.chore: 'chore' is not a change type (bugfix, feature, refactor)"
validate "type.docs = docs"             "type.docs: 'docs' is not a change type (bugfix, feature, refactor)"
validate "type.bugfix = bug,,defect"    "type.bugfix: an empty item in the list of candidates"
validate "priority = High,,Low"         "priority: an empty item in the list of candidates"
validate "type_labels.bugfix = bug"     "unknown key 'type_labels.bugfix'"
validate "priority_labels = p1,p2"      "unknown key 'priority_labels'"
validate "allowed_types = bugfix,chore" "allowed_types: 'chore' is not a change type"
validate "allowed_types ="              "allowed_types: names no change type"
validate "enabled = yes"                "enabled: 'yes' is not true or false"
validate "limits.five_hour_stop = 0"    "limits.five_hour_stop: '0' is not a percentage 1-100"
validate "limits.weekly_stop = 101"     "limits.weekly_stop: '101' is not a percentage 1-100"
validate "limits.five_hour_stop_outside = 40%" "limits.five_hour_stop_outside: '40%' is not a percentage 1-100"
validate "schedule.window = 25:00-07:00" "schedule.window: '25:00-07:00' is not HH:MM-HH:MM"
validate "schedule.window = 22-07"      "schedule.window: '22-07' is not HH:MM-HH:MM"
validate "schedule.days = mon,funday"   "schedule.days: 'funday' is not a day name"
validate "budget.weekly_usd = lots"     "budget.weekly_usd: 'lots' is not an amount in USD"
validate "attempts.max = 0"             "attempts.max: '0' is not a whole number >= 1"
validate "permission_mode = yolo"       "permission_mode: 'yolo' is not one of"
validate "label = other"                "duplicate key 'label' (first on line 2)"
validate "protected_paths ="            "protected_paths: names no glob"
validate "protected_paths = .env*,,x"   "protected_paths: an empty item in the glob list"
validate "protected_paths = /etc/**"    "protected_paths: '/etc/**' is not a glob relative to the worktree"
validate "protected_paths = ../x/**"    "protected_paths: '../x/**' is not a glob relative to the worktree"

name="protected_paths: the default, and a list of the user's own"
conf "# nothing set"
load; expect_code 0
expect_has "protected_paths = .gitlab-ci.yml,.github/**,Dockerfile*,docker-compose*.yml,.env*,.claude/**,ai/autopilot.conf,ai/docs/**,**/migrations/**"
conf "protected_paths = infra/**, .env*"
load; expect_code 0
expect_has "protected_paths = infra/**, .env*"

name="SDD directory: dir in .claude/regent.conf — the config is <dir>/autopilot.conf, the default protected paths follow"
P0=$P; P="$T/proj-sdd"; mkdir -p "$P/.claude" "$P/sdd/docs" "$P/ai"; printf 'dir=sdd\n' > "$P/.claude/regent.conf"
printf 'autonomy = mr\n' > "$P/sdd/autopilot.conf"; printf 'autonomy = bogus\n' > "$P/ai/autopilot.conf"
load; expect_code 0
expect_has "autonomy = mr"
expect_has ".claude/**,sdd/autopilot.conf,sdd/docs/**,**/migrations/**"
expect_not "ai/autopilot.conf"
printf 'bogus = 1\n' > "$P/sdd/autopilot.conf"
run "$(at 0 23 0)" tick; expect_code 2
expect_has "ERROR sdd/autopilot.conf:1 unknown key 'bogus'"
rm -f "$P/sdd/autopilot.conf"
run "$(at 0 23 0)" status; expect_code 2
expect_has "ERROR sdd/autopilot.conf missing"
name="SDD directory: REGENT_SDD_DIR wins over .claude/regent.conf"
printf 'autonomy = mr\n' > "$P/ai/autopilot.conf"
out=$(cd "$P" && HOME="$T/userhome" REGENT_SDD_DIR=ai "$BASH" -c '. "$1"; config_load || exit 1; echo "file=$CONFIG_FILE"; config_dump' _ "$CONFIG" 2>&1)
expect_has "file=ai/autopilot.conf"
expect_has "autonomy = mr"
P=$P0

name="validation: every bad line is reported, with its own line number"
conf "bogus = 1" "autonomy = full" "max_size = M"
run "$(at 0 23 0)" tick; expect_code 2
expect_has "ERROR ai/autopilot.conf:1 unknown key 'bogus'"
expect_has "ERROR ai/autopilot.conf:2 autonomy: 'full'"

name="validation: CRLF line endings are accepted"
printf 'enabled = true\r\nautonomy = mr\r\n' > "$P/ai/autopilot.conf"
run "$(at 0 23 0)" tick; expect_code 10

name="tick: no config file → exit 2"
rm -f "$P/ai/autopilot.conf"
run "$(at 0 23 0)" tick; expect_code 2
expect_has "ai/autopilot.conf missing"

name="tick: disabled → exit 11"
conf "enabled = false"
run "$(at 0 23 0)" tick; expect_code 11
expect_has "disabled"

# --- window ----------------------------------------------------------------------------------------------
# tick_at <expected exit> <label> <day> <hour> <minute>
tick_at() {
  name="window $CFG_DESC: $2"
  run "$(at "$3" "$4" "$5")" tick; expect_code "$1"
}
CFG_DESC="22:00-07:00"
conf "enabled = true" "schedule.window = 22:00-07:00"
tick_at 11 "Mon 21:59 outside" 0 21 59
tick_at 10 "Mon 22:00 inside"  0 22 0
expect_has "INFO gate passed (phase=window)"
tick_at 10 "Tue 02:00 inside"  1 2 0
tick_at 10 "Tue 06:59 inside"  1 6 59
tick_at 11 "Tue 07:00 outside" 1 7 0
expect_has "outside the window"

CFG_DESC="22:00-07:00 without mon"
conf "enabled = true" "schedule.days = tue,wed,thu,fri,sat,sun"
tick_at 11 "Mon 22:00 (window of Mon) outside" 0 22 0
tick_at 11 "Tue 02:00 (window of Mon) outside" 1 2 0
tick_at 10 "Tue 22:00 (window of Tue) inside"  1 22 0
tick_at 10 "Mon 02:00 (window of Sun) inside"  0 2 0

CFG_DESC="22:00-07:00 only mon"
conf "enabled = true" "schedule.days = mon"
tick_at 10 "Tue 02:00 (window of Mon) inside" 1 2 0
tick_at 11 "Tue 22:00 outside"                1 22 0

CFG_DESC="09:00-17:00"
conf "enabled = true" "schedule.window = 09:00-17:00" "schedule.days = mon,tue,wed,thu,fri"
tick_at 11 "Mon 08:59 outside" 0 8 59
tick_at 10 "Mon 09:00 inside"  0 9 0
tick_at 10 "Mon 16:59 inside"  0 16 59
tick_at 11 "Mon 17:00 outside" 0 17 0
tick_at 11 "Sat 12:00 outside" 5 12 0

CFG_DESC="00:00-00:00 (equal = always)"
conf "enabled = true" "schedule.window = 00:00-00:00"
tick_at 10 "Mon 00:00 inside" 0 0 0
tick_at 10 "Wed 13:37 inside" 2 13 37

name="outside: off → exit 11, reduced → the gate passes with phase=outside"
conf "enabled = true" "schedule.outside = off"
run "$(at 0 12 0)" tick; expect_code 11
conf "enabled = true" "schedule.outside = reduced"
run "$(at 0 12 0)" tick; expect_code 10
expect_has "INFO gate passed (phase=outside)"
run "$(at 0 23 0)" tick; expect_code 10
expect_has "INFO gate passed (phase=window)"

# --- kill switch -----------------------------------------------------------------------------------------
name="kill switch: stop → tick exits 11; resume → the gate passes"
conf "enabled = true"
run "$(at 0 23 0)" stop; expect_code 0
[ -f "$H/STOP" ] && ok || bad "no STOP file"
run "$(at 0 23 0)" tick; expect_code 11
expect_has "kill switch"
run "$(at 0 23 0)" status; expect_code 0
expect_has "kill switch: on"
run "$(at 0 23 0)" resume; expect_code 0
[ -f "$H/STOP" ] && bad "STOP file left" || ok
run "$(at 0 23 0)" tick; expect_code 10

name="kill switch: checked before the window"
run "$(at 0 23 0)" stop
conf "enabled = true" "schedule.outside = reduced"
run "$(at 0 12 0)" tick; expect_code 11
expect_has "kill switch"
run "$(at 0 23 0)" resume

# --- lock ------------------------------------------------------------------------------------------------
name="lock: released after a tick"
conf "enabled = true"
run "$(at 0 23 0)" tick; expect_code 10
[ -d "$LOCK" ] && bad "lock left after the tick" || ok

name="lock: a second tick while the lock is held exits 11"
mkdir -p "$LOCK"
echo "otherhost 4242 $(at 0 22 30)" > "$LOCK/owner"
run "$(at 0 23 0)" tick; expect_code 11
expect_has "locked by otherhost pid 4242"
[ -d "$LOCK" ] && ok || bad "a held lock was removed"
run "$(at 0 23 0)" status
expect_has "lock: held by otherhost pid 4242"

name="lock: a lock older than 6 hours is stale and removed"
echo "otherhost 4242 $(at 0 16 59)" > "$LOCK/owner"
run "$(at 0 23 0)" tick; expect_code 10
expect_has "stale lock removed"
expect_has "INFO gate passed"
[ -d "$LOCK" ] && bad "lock left after the tick" || ok

# --- status ----------------------------------------------------------------------------------------------
name="status: outside the window shows the next one"
conf "enabled = true" "autonomy = mr"
run "$(at 0 12 0)" status; expect_code 0
expect_has "enabled: true"
expect_has "autonomy: mr"
expect_has "phase: off"
expect_has "next window: 2026-11-16 22:00 - 2026-11-17 07:00"
expect_has "kill switch: off"
expect_has "lock: free"

name="status: inside a window that started yesterday"
run "$(at 1 3 0)" status; expect_code 0
expect_has "phase: window"
expect_has "current window: 2026-11-16 22:00 - 2026-11-17 07:00"

name="status: next window skips an excluded day"
conf "schedule.days = wed"
run "$(at 0 12 0)" status
expect_has "next window: 2026-11-18 22:00 - 2026-11-19 07:00"

# --- doctor ----------------------------------------------------------------------------------------------
good_conf() { conf "enabled = true" "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" "base_branch = main" "$@"; }

# --- status, offline (what waits for a person) -----------------------------------------------------------
# a fixture snapshot of a live tick (human.tsv) and archive.parked; the fake curl logs every call it gets
PD=$(dirname "$LOCK"); CURL_LOG="$T/curl.calls"; export FAKE_CURL_LOG="$CURL_LOG"
TAB=$(printf '\t')
STAT_NOW=$(at 1 3 0)         # Tue 03:00, inside the window of Monday night
hrow() { printf '%s\n' "$@" | tr '|' '\t'; }
write_human() {   # write_human <idle>: the header (written 02:30) and the rows
  mkdir -p "$PD"
  { printf '#regent-human\t1\t%s\t%s\t%s\n' "$(( STAT_NOW - 1800 ))" "$(( STAT_NOW - 600 ))" "$1"
    hrow "needs-human|7|apply|$(( STAT_NOW - 7200 ))|Which database?|answer in a comment on the issue, then remove \`regent-needs-human\`|https://github.com/acme/app/issues/7|Add storage"
    hrow "failed|8|verify|$(( STAT_NOW - 3600 ))|the verify step failed twice|read the last comment and the report, then remove \`regent-failed\` to try again|https://github.com/acme/app/issues/8|Fix login"
    hrow "blocked|3|-|$(( STAT_NOW - 5400 ))|blocked by 7|nothing: it waits for the issue it is blocked by|-|Needs storage"
    hrow "review|4|-|$(( STAT_NOW - 900 ))|-|review and merge the MR|https://github.com/acme/app/pull/4|Add ping"
    hrow "archive-review|5-old|archive|$(( STAT_NOW - 400 ))|the archive MR is open|review and merge the archive MR|https://github.com/acme/app/pull/9|docs: archive 5-old"
  } > "$PD/human.tsv"
  printf '6-done\t%s\tparked\tarchive session failed\t-\n' "$(( STAT_NOW - 10000 ))" > "$PD/archive.parked"
}

name="status: offline by default — the state line (the strip's label), the limits, what waits for you with reason and to-do, blocked, in review; no tracker call"
good_conf "git.push_url = https://git.example.com/acme/app.git"
rm -rf "$PD"; : > "$CURL_LOG"; write_human 1
run "$STAT_NOW" status; expect_code 0
expect_has "state: Waiting for you · 3 — nothing else to run · 2 in review"
[ "$(printf '%s\n' "$out" | sed -n 1p)" = "state: Waiting for you · 3 — nothing else to run · 2 in review" ] && ok || bad "the state line is not the first line"
expect_has "enabled: true"
expect_has "lock: free"
expect_has "limits: ok — remaining"
expect_has "waiting for you (3) — as of 2026-11-17 02:30:"
expect_has "  7 needs-human apply since 2026-11-17 01:00 — Which database?"
expect_has "      → answer in a comment on the issue, then remove \`regent-needs-human\` https://github.com/acme/app/issues/7"
expect_has "  8 failed verify since 2026-11-17 02:00 — the verify step failed twice"
expect_has "  6-done archive archive since 2026-11-17 00:13 — archive session failed"
expect_has "blocked (1):"
expect_has "  3 since 2026-11-17 01:30 — blocked by 7"
expect_has "in review (2):"
expect_has "  4 — Add ping https://github.com/acme/app/pull/4"
expect_has "  5-old — docs: archive 5-old https://github.com/acme/app/pull/9"
expect_has "runnable issues: autopilot.sh status --tracker (asks the tracker)"
expect_not "issue 7:"
expect_eq "$(grep -c '^CALL' "$CURL_LOG")" 0

name="status: the same fixture with a tick that was not idle — Working, with the waiting count appended"
write_human 0
run "$STAT_NOW" status; expect_code 0
expect_has "state: Working — one step per tick while the window is open · 3 waiting for you"
expect_eq "$(grep -c '^CALL' "$CURL_LOG")" 0

name="status: without human.tsv, waiting for you is unknown and says how to ask the tracker (archive.parked alone still counts)"
rm -f "$PD/human.tsv" "$PD/archive.parked"
run "$STAT_NOW" status; expect_code 0
expect_has "state: Working — one step per tick while the window is open"
expect_has "waiting for you: unknown — no tick has read the tracker yet (status --tracker asks it)"
expect_not "waiting for you ("
expect_eq "$(grep -c '^CALL' "$CURL_LOG")" 0

name="status: no lock directory and no state at all — nothing on stderr"
rm -rf "$PD"
err=$(cd "$P" && env HOME="$T/userhome" PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$ENVF" REGENT_AUTOPILOT_NOW="$STAT_NOW" "$BASH" "$AP" status 2>&1 >/dev/null)
out=$err; expect_eq "$err" ""

name="status: stopped, outside the window and shadow follow the same rule as the board"
touch "$H/STOP"; printf 'stopped by test\n' > "$H/STOP"
run "$STAT_NOW" status; expect_has "state: Stopped — stopped by test · autopilot.sh resume removes it"
rm -f "$H/STOP"
run "$(at 1 12 0)" status; expect_has "state: Waiting for the window — opens at 22:00"
conf "enabled = false"
run "$STAT_NOW" status; expect_has "state: Stopped — enabled = false in ai/autopilot.conf"
good_conf "git.push_url = https://git.example.com/acme/app.git" "mode = shadow"
write_human 1
run "$STAT_NOW" status; expect_has "state: Shadow — each tick logs what it would do and writes nothing else · 3 waiting for you"
good_conf "git.push_url = https://git.example.com/acme/app.git"
run "$(at 1 12 0)" status
expect_has "state: Waiting for you · 3 — nothing else to run · window opens at 22:00 · 2 in review"

name="status --tracker: the first lines and the runnable issues, which ask the tracker (a call is made); no state or waiting lines"
printf "REGENT_TRACKER_TOKEN=tok-status\n" > "$ENVF"; chmod 600 "$ENVF"
: > "$CURL_LOG"
run "$STAT_NOW" status --tracker; expect_code 0
expect_has "enabled: true"
expect_has "runnable issues: 0 (0 skipped, 0 of a foreign author)"
expect_not "state:"
expect_not "waiting for you"
[ "$(grep -c '^CALL' "$CURL_LOG")" -ge 1 ] && ok || bad "status --tracker made no tracker call"
run "$STAT_NOW" status --bogus; expect_code 2
rm -rf "$PD"; unset FAKE_CURL_LOG

name="doctor: a complete fixture → RESULT: OK"
good_conf "git.push_url = https://git.example.com/acme/app.git"
printf '# secrets\nREGENT_TRACKER_TOKEN=tok-secret-123\nREGENT_GIT_TOKEN=tok-git-456\n' > "$ENVF"
chmod 600 "$ENVF"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "RESULT: OK"
expect_has "REGENT_TRACKER_TOKEN set"
expect_not "tok-secret-123"
expect_has "OK pushes authenticate with REGENT_GIT_TOKEN on git.example.com only"
expect_not "tok-git-456"

name="doctor: model routing — off with every key empty; the keys that are set, with the A/B pointer"
expect_has "OK model routing: off"
name="doctor: type and priority on github — labels + the issue type; the effective values in the type lines' order"
expect_has "OK type/priority: labels + GitHub issue type (an organization's issue types)"
expect_has "OK type: bugfix = bug · feature = (none) · refactor = refactor — the first match in this order wins, none → feature"
expect_has "OK priority: priority:high,priority:medium,priority:low — highest first, none → last"
good_conf "git.push_url = https://git.example.com/acme/app.git" "type.refactor = refactor,cleanup" "type.bugfix = off" "priority ="
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK type: refactor = refactor,cleanup · bugfix = off · feature = (none) — the first match in this order wins, none → feature"
expect_has "OK priority: (none) — highest first, none → last"
name="doctor: archive = in-mr — an OK line naming the place of the archive; mr on trello or jira — a WARN"
good_conf "git.push_url = https://git.example.com/acme/app.git" "archive = in-mr"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK archive: in-mr — /regent:archive on the change branch before the MR"
expect_not "archive = mr needs merge requests"
good_conf "git.push_url = https://git.example.com/acme/app.git" "archive = mr"
run "$(at 0 23 0)" doctor; expect_code 0
expect_not "OK archive: in-mr"
expect_not "archive = mr needs merge requests"
conf "tracker = trello" "tracker.project = b0ard" "archive = mr"
run "$(at 0 23 0)" doctor
expect_has "WARN  archive = mr needs merge requests (github|gitlab) — nothing is archived"
conf "tracker = jira" "tracker.host = acme.atlassian.net" "tracker.project = PROJ" "archive = mr"
run "$(at 0 23 0)" doctor
expect_has "WARN  archive = mr needs merge requests (github|gitlab) — nothing is archived"
conf "tracker = trello" "tracker.project = b0ard" "archive = in-mr"
run "$(at 0 23 0)" doctor
expect_has "OK archive: in-mr — /regent:archive on the change branch before the MR"
good_conf "git.push_url = https://git.example.com/acme/app.git"

name="doctor: archive on and allowed_tools without Bash(mkdir:*) → WARN naming the key; with it, or archive = off, no WARN"
good_conf "git.push_url = https://git.example.com/acme/app.git" "archive = in-mr" "allowed_tools = Read,Write,Edit,Bash(git:*)"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "allowed_tools has no Bash(mkdir:*)"
good_conf "git.push_url = https://git.example.com/acme/app.git" "archive = mr"
run "$(at 0 23 0)" doctor; expect_code 0
expect_not "allowed_tools has no Bash(mkdir:*)"
good_conf "git.push_url = https://git.example.com/acme/app.git" "archive = off" "allowed_tools = Read,Write,Edit,Bash(git:*)"
run "$(at 0 23 0)" doctor; expect_code 0
expect_not "allowed_tools has no Bash(mkdir:*)"
good_conf "git.push_url = https://git.example.com/acme/app.git" "archive = mr" "allowed_tools = Read, Write ,Bash(git:*), Bash(mkdir:*)"
run "$(at 0 23 0)" doctor; expect_code 0
expect_not "allowed_tools has no Bash(mkdir:*)"
good_conf "git.push_url = https://git.example.com/acme/app.git"

name="doctor: the installed schedule job runs another plugin path → WARN; this plugin's path → OK; none installed → silent"
run "$(at 0 23 0)" doctor
expect_not "schedule job"
SU="$T/userhome/.config/systemd/user"; mkdir -p "$SU"
PID_=$(cd "$P" && basename "$(pwd)")-$(cd "$P" && pwd | cksum | cut -d' ' -f1)
printf '[Service]\nExecStart="/bin/bash" "/old/cache/regent/2.2.0/scripts/autopilot.sh" tick\n' > "$SU/regent-autopilot-$PID_.service"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  schedule job $SU/regent-autopilot-$PID_.service runs /old/cache/regent/2.2.0/scripts/autopilot.sh, not this plugin"
printf '[Service]\nExecStart="/bin/bash" "%s" tick\n' "$(cd "$HERE/.." && pwd)/autopilot.sh" > "$SU/regent-autopilot-$PID_.service"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK schedule job $SU/regent-autopilot-$PID_.service runs this plugin"
rm -f "$SU/regent-autopilot-$PID_.service"

name="notify: notify.command is a key (default empty, the template carries it); a value with spaces, quotes and a variable loads as written"
conf "# nothing set"
load; expect_code 0
expect_has "notify.command = "
conf 'notify.command = ~/bin/regent-notify.sh "$@"'
load; expect_code 0
expect_has 'notify.command = ~/bin/regent-notify.sh "$@"'
grep -q '^notify.command =' "$TEMPLATE" && ok || bad "the template has no notify.command line"

name="doctor: smoke — no target → INFO; with one: OK, or WARN with the last line of a failing smoke-ready; the runner's secrets stay out; make smoke never runs"
good_conf "git.push_url = https://git.example.com/acme/app.git"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "INFO  smoke: no \`make smoke\`"
printf '.PHONY: smoke\nsmoke := no target\ntest: smoke.txt\n' > "$P/Makefile"
run "$(at 0 23 0)" doctor; expect_has "INFO  smoke: no \`make smoke\`"
printf 'smoke:\n\t@touch smoke.ran\n' > "$P/Makefile"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK smoke: make smoke (no smoke-ready target"
printf 'smoke: smoke-ready\n\t@touch smoke.ran\nsmoke-ready:\n\t@test -z "$$REGENT_TRACKER_TOKEN"\n' > "$P/Makefile"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK smoke: make smoke, its requirements are met on this host"
printf 'smoke:\n\t@touch smoke.ran\nsmoke-ready:\n\t@echo checking; echo "no database on port 5432"; exit 1\n' > "$P/Makefile"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  smoke: make smoke cannot run on this host — no database on port 5432; the MRs"
[ ! -e "$P/smoke.ran" ] && ok || bad "doctor ran make smoke"
rm -f "$P/Makefile"

name="doctor: notify — off with the command empty; the first word found on PATH or by path, ~ expanded; not found → WARN; the rest of the command is never printed"
good_conf "git.push_url = https://git.example.com/acme/app.git"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK notify: off (notify.command empty)"
good_conf "git.push_url = https://git.example.com/acme/app.git" 'notify.command = ls "$@"'
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK notify: ls on every new park (from conf)"
mkdir -p "$T/userhome/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/userhome/bin/n.sh"; chmod +x "$T/userhome/bin/n.sh"
good_conf "git.push_url = https://git.example.com/acme/app.git" 'notify.command = ~/bin/n.sh "$@"'
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK notify: $T/userhome/bin/n.sh on every new park (from conf)"
good_conf "git.push_url = https://git.example.com/acme/app.git" 'notify.command = no-such-notifier --url https://ntfy.example/topic?auth=s3cr3t-TOKEN "$@"'
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  notify: no-such-notifier not found (from conf)"
expect_not "s3cr3t-TOKEN"
expect_not "ntfy.example"
expect_not "OK notify"
cp "$ENVF" "$ENVF.keep"
printf 'REGENT_NOTIFY_COMMAND=ls --secret=s3cr3t-ENV "$@"\n' >> "$ENVF"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK notify: ls on every new park (from env)"
expect_not "s3cr3t-ENV"
expect_not "no-such-notifier"
cp "$ENVF.keep" "$ENVF"
good_conf "git.push_url = https://git.example.com/acme/app.git"

name="doctor: model routing — the keys that are set, with the A/B pointer"
good_conf "git.push_url = https://git.example.com/acme/app.git" "model = opus" "model.S = sonnet" "effort.verify = high"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK model routing: model.S = sonnet, effort.verify = high — a route needs its A/B first (docs/evals.md#model-routing-ab)"
expect_not "model = opus,"
good_conf "git.push_url = https://git.example.com/acme/app.git"

name="doctor: the sha256 tool of the audit checksum (E16) — OK naming it; none that works → WARN"
run "$(at 0 23 0)" doctor; expect_code 0
printf '%s\n' "$out" | grep -qE '^OK sha256: (sha256sum|shasum|openssl)$' && ok || bad "no OK sha256 line"
for t in sha256sum shasum openssl; do printf '#!/bin/sh\nexit 1\n' > "$T/bin/$t"; chmod +x "$T/bin/$t"; done
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  no sha256 tool (sha256sum, shasum, openssl) — MRs get no audit checksum"
expect_not "OK sha256:"
rm -f "$T/bin/sha256sum" "$T/bin/shasum" "$T/bin/openssl"

name="doctor: REGENT_GIT_TOKEN with a credential helper still configured (plain or URL-scoped) → WARN naming it"
printf '[credential]\n\thelper = store\n[credential "https://git.example.com"]\n\thelper = osxkeychain\n' > "$T/userhome/.gitconfig"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  a credential helper is still configured (credential.helper,credential.https://git.example.com.helper) — sessions can ask it with git credential fill; remove it"
rm -f "$T/userhome/.gitconfig"
name="doctor: REGENT_GIT_TOKEN with an ssh push URL → WARN, the token unused"
good_conf "git.push_url = git@example.com:acme/app.git"
run "$(at 0 23 0)" doctor
expect_has "WARN  REGENT_GIT_TOKEN is set, but the push URL (git.push_url, else origin) is not an http(s) URL"
name="doctor: no REGENT_GIT_TOKEN → WARN that the pushes use the machine's helpers"
printf 'REGENT_TRACKER_TOKEN=tok-secret-123\n' > "$T/notok.env"; chmod 600 "$T/notok.env"
ENVF0=$ENVF; ENVF="$T/notok.env"; good_conf
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  REGENT_GIT_TOKEN not set — pushes use this machine's git credential helpers"
ENVF=$ENVF0
expect_has "OK tracker token user: regent-bot"
expect_has "OK base branch main: regent-bot cannot push to it directly"

name="doctor: the token's user in allowed_authors is an ERROR"
conf "enabled = true" "tracker = github" "tracker.project = acme/app" "allowed_authors = alice,Regent-Bot" "base_branch = main"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR the token's user regent-bot is in allowed_authors"

name="doctor: an unprotected base branch — ERROR in autonomy = mr, WARN in spec"
export FAKE_RULES='[]' FAKE_PROTECTED=false
good_conf "autonomy = mr"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR base branch main is open to a direct push by regent-bot"
good_conf "autonomy = spec"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  base branch main is open to a direct push by regent-bot"
expect_has "RESULT: WARN"
unset FAKE_RULES FAKE_PROTECTED

name="doctor: protection the token cannot read → WARN unknown, also in autonomy = mr"
export FAKE_STATUS=403
good_conf "autonomy = mr"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  base branch main: protection unknown"
unset FAKE_STATUS

name="doctor: a world-writable ai/autopilot.conf is an ERROR"
good_conf
chmod 666 "$P/ai/autopilot.conf"
run "$(at 0 23 0)" doctor
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) ok; ok ;;
  *) expect_code 1; expect_has "ERROR ai/autopilot.conf is world-writable" ;;
esac
chmod 644 "$P/ai/autopilot.conf"

name="doctor: test_env_file missing is an ERROR; git.push_url named"
good_conf "test_env_file = ~/no-such.env" "git.push_url = git@example.com:acme/app.git"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR test_env_file $T/userhome/no-such.env not readable"
expect_has "OK pushes go to git.push_url git@example.com:acme/app.git"

name="validation: the E4 keys"
validate_e4() { conf "label = regent" "$1"; load; expect_code 1; expect_has "$2"; }
validate_e4 "git.push_url = https://bot:s3cret@example.com/a.git" "git.push_url: holds a password"
validate_e4 "isolation.network = exa mple.com" "is not a host name"
validate_e4 "isolation.network = https://example.com" "is not a host name"
validate_e4 "isolation.deny_read = ~/../etc" "is not a path pattern"
validate_e4 "isolation.deny_read = Read(x)" "is not a path pattern"
conf "isolation.network = *.npmjs.org,example.com:8443" "isolation.deny_read =" "git.push_url = https://example.com/a.git"
load; expect_code 0
expect_has "isolation.network = *.npmjs.org,example.com:8443"

name="doctor: a 644 env file is an ERROR"
chmod 644 "$ENVF"
run "$(at 0 23 0)" doctor
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) ok; ok; ok ;;
  *) expect_code 1; expect_has "ERROR env file"; expect_has "RESULT: ERROR" ;;
esac
chmod 600 "$ENVF"

name="doctor: empty allowed_authors on github is an ERROR"
conf "tracker = github" "tracker.project = acme/app"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR allowed_authors is empty"

name="doctor: trello needs no allowed_authors but needs REGENT_TRELLO_KEY"
conf "tracker = trello" "tracker.project = b0ard"
run "$(at 0 23 0)" doctor; expect_code 1
expect_not "allowed_authors is empty"
expect_has "ERROR REGENT_TRELLO_KEY not set"
expect_has "ERROR REGENT_GIT_TOKEN is set but REGENT_GIT_USER is not — tracker trello"

name="doctor (E17): jira cloud — allowed_authors empty, REGENT_JIRA_EMAIL missing, a label with a space → ERROR"
conf "tracker = jira" "tracker.host = acme.atlassian.net" "tracker.project = PROJ" "label = regent team" \
  "priority = Highest, High,Medium" "type.feature = New Feature"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR allowed_authors is empty — on jira anyone who can label an issue would feed the model"
expect_has "ERROR REGENT_JIRA_EMAIL not set"
expect_has "ERROR label 'regent team' has a space — a Jira label cannot"
name="doctor: a type.* or priority candidate with a space is fine on Jira (it can match the issue type or the priority)"
expect_not "'New Feature'"
expect_not "'Highest'"
expect_has "OK type/priority: labels + Jira issue type and priority (their names)"
expect_has "OK type: feature = New Feature · bugfix = bug · refactor = refactor — the first match in this order wins, none → feature"
expect_has "OK priority: Highest, High,Medium — highest first, none → last"
name="doctor (E17): jira cloud — the rest"
expect_has "ERROR REGENT_GIT_TOKEN is set but REGENT_GIT_USER is not — tracker jira"
expect_not "jira.api = cloud on"
expect_not "tracker token user"
name="doctor (E17): jira without tracker.host → ERROR"
conf "tracker = jira" "tracker.project = PROJ" "allowed_authors = acc-alice"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR tracker.host is empty (jira needs the host)"
name="doctor (E17): jira dc on acme.atlassian.net → WARN; the dc user, the issue type, the default status keys"
conf "tracker = jira" "jira.api = dc" "tracker.host = acme.atlassian.net" "tracker.project = PROJ" "allowed_authors = alice"
run "$(at 0 23 0)" doctor
expect_has "WARN  jira.api = dc on acme.atlassian.net — an Atlassian Cloud site answers REST v3"
expect_has "OK tracker token user: regent-bot"
expect_has "OK tracker list: 0 open issues carry the label regent"
expect_has "OK jira.issue_type Task: an issue type of PROJ"
expect_has "OK status.working: In Progress (a status of project PROJ)"
expect_has "OK status.review: Code Review (a status of project PROJ)"
expect_has "WARN  status.parked: none of 'Blocked,On Hold' is a status of project PROJ — labels only"
expect_has "WARN  base branch"
expect_not "ERROR REGENT_JIRA_EMAIL"
name="doctor (E17): jira cloud on a host outside atlassian.net → WARN; createmeta without the issue type → WARN; status keys set"
export REGENT_JIRA_EMAIL=bot@example.com FAKE_JIRA_TYPES='{"issueTypes":[{"name":"Bug"},{"name":"Story"}]}'
conf "tracker = jira" "tracker.host = jira.example.com:8443/jira" "tracker.project = PROJ" "allowed_authors = acc-alice" \
  "status.working = In Progress" "status.parked = off" "status.todo = Backlog"
run "$(at 0 23 0)" doctor
expect_has "WARN  jira.api = cloud on jira.example.com, which is not *.atlassian.net"
expect_has "OK REGENT_JIRA_EMAIL set (from the environment)"
expect_has "OK tracker token user: acc-bot"
expect_has "WARN  jira.issue_type 'Task' is not an issue type of PROJ (Bug, Story)"
expect_has "OK status.working: In Progress (a status of project PROJ)"
expect_has "OK status.parked: off"
expect_has "OK status.todo: ignored on Jira — a new issue starts in its workflow's initial status"
name="doctor (E17): createmeta refused → a WARN, not an ERROR"
export FAKE_JIRA_TYPES_STATUS=403
run "$(at 0 23 0)" doctor
expect_has "WARN  jira.issue_type 'Task' not checked — the project's issue types are not readable: ERROR 403"
expect_not "ERROR jira.issue_type"
unset REGENT_JIRA_EMAIL FAKE_JIRA_TYPES FAKE_JIRA_TYPES_STATUS

name="doctor: trello status — a state's list, off, none of the candidates (WARN); status.todo not a list (WARN)"
cp "$ENVF" "$T/env.keep"; printf 'REGENT_TRELLO_KEY=trello-key\n' >> "$ENVF"
conf "tracker = trello" "tracker.project = b0ard" "status.review = off" "status.todo = Backlog"
run "$(at 0 23 0)" doctor
expect_has "OK tracker token user: regent-bot"
expect_has "OK status.working: In Progress (an open list of board b0ard)"
expect_has "OK status.review: off"
expect_has "WARN  status.parked: none of 'Blocked,On Hold' is an open list of board b0ard — labels only"
expect_has "WARN  status.todo: none of 'Backlog' is an open list of board b0ard — create"
expect_not "INFO  status"
conf "tracker = trello" "tracker.project = b0ard" "status.todo = to do"
run "$(at 0 23 0)" doctor
expect_has "OK status.todo: To Do (an open list of board b0ard)"
expect_has "OK type/priority: labels only (Trello has no native type or priority)"
name="doctor: trello lists unreadable → a WARN"
export FAKE_TRELLO_LISTS_STATUS=401
run "$(at 0 23 0)" doctor
expect_has "WARN  status.* not checked — the tracker's lists, statuses or labels are not readable: ERROR 401"
expect_not "status.working"
unset FAKE_TRELLO_LISTS_STATUS; cp "$T/env.keep" "$ENVF"; chmod 600 "$ENVF"

name="doctor: gitlab needs tracker.host"
conf "tracker = gitlab" "tracker.project = g/n" "allowed_authors = alice"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR tracker.host is empty"
expect_not "status."
name="doctor: the quick start's own config and secrets (docs/autopilot.md, README.md) → no ERROR"
# ini_block <file> <heading> <first key>: the ```ini block under the heading that has the key, without its indent
ini_block() {
  awk -v h="$2" -v k="$3" '$0 == h { on = 1; next } on && /^## / { exit }
    on && /^ *```ini$/ { b = 1; t = ""; next }
    b && /^ *```$/ { b = 0; if (index("\n" t, "\n" k)) { printf "%s", t; exit }; next }
    b { sub(/^ +/, ""); t = t $0 "\n" }' "$1"
}
DOCS="$HERE/../.."
cp "$ENVF" "$T/env.keep"
ini_block "$DOCS/docs/autopilot.md" "## Quick start (GitLab)" REGENT_TRACKER_TOKEN | sed "s/<the bot's token>/tok-quick/" > "$ENVF"; chmod 600 "$ENVF"
expect_eq "$(grep -c '=tok-quick$' "$ENVF" | tr -d ' ')" 2
export FAKE_CAN_PUSH=false
for f in "docs/autopilot.md|## Quick start (GitLab)" "README.md|## Autopilot (optional)"; do
  ini_block "$DOCS/${f%%|*}" "${f#*|}" tracker.host > "$P/ai/autopilot.conf"
  grep -q '^tracker.host = gitlab.example.com' "$P/ai/autopilot.conf" && ok || bad "no config block in ${f%%|*}"
  printf 'git.push_url = https://gitlab.example.com/group/app.git\n' >> "$P/ai/autopilot.conf"
  run "$(at 0 23 0)" doctor; expect_code 0
  expect_not "ERROR"
  expect_has "OK tracker gitlab project group/app"
  expect_has "OK pushes authenticate with REGENT_GIT_TOKEN on gitlab.example.com only"
done
unset FAKE_CAN_PUSH; cp "$T/env.keep" "$ENVF"; chmod 600 "$ENVF"
name="doctor: gitlab status — a state's label (default candidates, a scoped one), off, none (WARN); status.todo not a label (WARN)"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = g/n" "allowed_authors = alice" \
  "status.review = Workflow::Review" "status.parked = off" "status.todo = Backlog"
run "$(at 0 23 0)" doctor
expect_has "OK status.working: Doing (a label of project g/n)"
expect_has "OK status.review: workflow::review (a label of project g/n)"
expect_has "OK status.parked: off"
expect_has "WARN  status.todo: none of 'Backlog' is a label of project g/n — new issues are created without a status label"
expect_not "INFO  status"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = g/n" "allowed_authors = alice" "status.todo = 11"
run "$(at 0 23 0)" doctor
expect_has "OK status.todo: To Do (a label of project g/n)"
expect_has "OK type/priority: labels + GitLab issue_type (issue, incident, task, test_case …)"
expect_has "WARN  status.review: none of 'Review,In Review,Code Review' is a label of project g/n — labels only"
expect_has "WARN  status.parked: none of 'Blocked,On Hold' is a label of project g/n — labels only"
name="doctor: github without github.project — the INFO line, no GraphQL"
conf "tracker = github" "tracker.project = acme/app" "allowed_authors = alice"
run "$(at 0 23 0)" doctor
expect_has "INFO  status.* not used on github — set github.project to move the Status field of a project"
expect_not "OK status."
name="doctor: github status — the field's options (GitHub's default: working matches, review and parked WARN), off, todo"
conf "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" "github.project = orgs/acme/5" \
  "status.parked = off" "status.todo = Backlog"
run "$(at 0 23 0)" doctor
expect_has "OK status.working: In Progress (an option of field Status in project orgs/acme/5)"
expect_has "WARN  status.review: none of 'Review,In Review,Code Review' is an option of field Status in project orgs/acme/5 — labels only"
expect_has "OK status.parked: off"
expect_has "WARN  status.todo: none of 'Backlog' is an option of field Status in project orgs/acme/5 — new issues are created outside the project"
expect_not "INFO  status"
conf "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" \
  "github.project = https://github.com/orgs/acme/projects/5" "status.todo = todo"
run "$(at 0 23 0)" doctor
expect_has "OK status.todo: Todo (an option of field Status in project orgs/acme/5)"
name="doctor: github project not readable / no such field → ERROR naming the token's permission / the key"
export FAKE_GH_PROJECT='{"data":{"owner":{"projectV2":null}},"errors":[{"type":"NOT_FOUND","message":"Could not resolve to a ProjectV2 with the number 5."}]}'
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR status.*: project https://github.com/orgs/acme/projects/5 not readable: ERROR 200 Could not resolve to a ProjectV2 with the number 5. — the token needs the project scope (classic token) or Projects: read and write on the project's owner (fine-grained token)"
expect_not "OK status."
export FAKE_GH_PROJECT='{"data":{"owner":{"projectV2":{"id":"PVT_1","field":{}}}}}'
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR status.*: project orgs/acme/5 has no single-select field 'Status' (github.status_field) — set github.status_field to the field's name"
unset FAKE_GH_PROJECT

name="doctor: no token, not an SDD project, an invalid config"
rm -f "$ENVF"
mv "$P/ai/docs" "$P/ai/docs-off"
conf "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" "max_size = XL"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "WARN  no env file"
expect_has "ERROR ai/autopilot.conf:4 max_size"
expect_has "ERROR not an SDD project"
good_conf
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR REGENT_TRACKER_TOKEN not set"
mv "$P/ai/docs-off" "$P/ai/docs"

name="doctor: the token from the environment wins over the env file"
printf 'REGENT_TRACKER_TOKEN="from-file"\n' > "$ENVF"; chmod 600 "$ENVF"
out=$(cd "$P" && REGENT_AUTOPILOT_ENV="$ENVF" REGENT_TRACKER_TOKEN=from-env "$BASH" -c '. "$1"; config_load_env; echo "tok=$REGENT_TRACKER_TOKEN"' _ "$CONFIG")
expect_has "tok=from-env"
out=$(cd "$P" && env -u REGENT_TRACKER_TOKEN REGENT_AUTOPILOT_ENV="$ENVF" "$BASH" -c '. "$1"; config_load_env; echo "tok=$REGENT_TRACKER_TOKEN"' _ "$CONFIG")
expect_has "tok=from-file"

# --- doctor (H2) ----------------------------------------------------------------------------------------
printf 'REGENT_TRACKER_TOKEN=tok-secret-123\nREGENT_GIT_TOKEN=tok-git-456\n' > "$ENVF"; chmod 600 "$ENVF"
good_conf "git.push_url = https://git.example.com/acme/app.git"

name="doctor: the token lists the project's issues → OK with the count"
export FAKE_ISSUES='[{"number":1,"state":"open","title":"a","user":{"login":"alice"},"created_at":"2026-11-10T10:00:00Z","labels":[{"name":"regent"}]},{"number":2,"state":"open","title":"b","user":{"login":"alice"},"created_at":"2026-11-11T10:00:00Z","labels":[{"name":"regent"}]}]'
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK tracker list: 2 open issues carry the label regent"
unset FAKE_ISSUES
name="doctor: the token cannot list the issues (403) → ERROR with the adapter's first stderr line"
export FAKE_LIST_STATUS=403
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR the tracker token cannot list the issues of acme/app: ERROR 403 "
expect_has "Resource not accessible"
expect_has "OK tracker token user: regent-bot"
unset FAKE_LIST_STATUS

name="doctor: the worktree root under a .claude/ directory → ERROR"
H0=$H; H="$T/x/.claude/aphome"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR autopilot's worktrees are under a .claude/ directory ($H/proj-"
expect_has "set REGENT_AUTOPILOT_HOME elsewhere"
H=$H0
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK worktrees under $H/proj-"

name="doctor: the project root under a .claude/ directory → WARN only"
P0=$P; P="$T/y/.claude/proj"; mkdir -p "$P/ai/docs"; cp "$P0/ai/autopilot.conf" "$P/ai/autopilot.conf"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "/y/.claude/proj is under a .claude/ directory — Claude Code denies writes there"
expect_not "ERROR autopilot's worktrees"
P=$P0

name="doctor: ai/ ignored through a core.excludesFile in HOME → ERROR naming the file and line"
git init -q "$P"
printf 'node_modules/\nai/\n' > "$T/userhome/global-ignore"
printf '[core]\n\texcludesFile = %s\n' "$T/userhome/global-ignore" > "$T/userhome/.gitconfig"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "ERROR ai/ is ignored by $T/userhome/global-ignore:2 — the skills cannot commit new artifacts; remove the pattern (a global excludes file counts)"
rm -f "$T/userhome/.gitconfig"
run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK ai/ not ignored by git"
name="doctor: the SDD directory of .claude/regent.conf (dir) — its docs/ and its ignore check, not ai/'s"
mkdir -p "$P/.claude" "$P/docs/sdd/docs" && printf 'dir=docs/sdd\n' > "$P/.claude/regent.conf"
printf 'docs/sdd/\n' > "$P/.git/info/exclude"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "OK SDD project (docs/sdd/docs/)"
expect_has "ERROR docs/sdd/ is ignored by .git/info/exclude:1"
: > "$P/.git/info/exclude"; rm -rf "$P/docs/sdd/docs"
run "$(at 0 23 0)" doctor; expect_code 1
expect_has "OK docs/sdd/ not ignored by git"
expect_has "ERROR not an SDD project: no docs/sdd/docs/ here"
rm -rf "$P/.claude" "$P/docs"
rm -rf "$P/.git"

name="doctor: the Claude Code version — older → WARN (the minimum is read, not measured), equal or newer → OK, garbage → WARN"
FAKE_CLAUDE_VERSION="2.1.218 (Claude Code)" run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  Claude Code 2.1.218 is older than 2.1.219 — the sandbox's network allow-list may not be strict there (a minimum read from the docs, not measured); update Claude Code"
expect_has "RESULT: WARN"
FAKE_CLAUDE_VERSION="2.1.219 (Claude Code)" run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK Claude Code 2.1.219"
FAKE_CLAUDE_VERSION="2.1.323" run "$(at 0 23 0)" doctor; expect_code 0
expect_has "OK Claude Code 2.1.323"
expect_has "RESULT: OK"
FAKE_CLAUDE_VERSION="2.2.0" run "$(at 0 23 0)" doctor
expect_has "OK Claude Code 2.2.0"
FAKE_CLAUDE_VERSION="Claude Code (dev build)" run "$(at 0 23 0)" doctor; expect_code 0
expect_has "WARN  claude --version printed no version (Claude Code (dev build))"

# --- per-project env files (H2) ---------------------------------------------------------------------------
PENV="$T/autopilot.d/proj.env"
mkdir -p "$T/autopilot.d" "$T/other/ai/docs" "$T/third/ai/docs"
printf 'REGENT_TRACKER_TOKEN=global-tok\nREGENT_REPORT_WEBHOOK=https://hooks.example.com/global\n' > "$ENVF"; chmod 600 "$ENVF"
printf 'export REGENT_TRACKER_TOKEN="proj-tok"\n' > "$PENV"; chmod 600 "$PENV"
printf 'REGENT_TRACKER_TOKEN=other-tok\n' > "$T/autopilot.d/other.env"; chmod 600 "$T/autopilot.d/other.env"
# envload [env…]: config_load_env in the project, then the token, the webhook and the file-derived list
envload() {
  out=$(cd "$P" && env -u REGENT_TRACKER_TOKEN -u REGENT_REPORT_WEBHOOK -u REGENT_BUDGET_WEEKLY_USD REGENT_AUTOPILOT_ENV="$ENVF" "$@" \
    "$BASH" -c '. "$1"; config_load_env; echo "tok=${REGENT_TRACKER_TOKEN:-unset} hook=${REGENT_REPORT_WEBHOOK:-unset} weekly=${REGENT_BUDGET_WEEKLY_USD:-unset} set=$REGENT_AUTOPILOT_ENV_SET"' _ "$CONFIG")
}
# child <dir>: config_load_env in the project, then a child process in <dir> loads its own
child() {
  out=$(cd "$P" && env -u REGENT_TRACKER_TOKEN -u REGENT_REPORT_WEBHOOK REGENT_AUTOPILOT_ENV="$ENVF" "$BASH" -c '
    . "$1"; config_load_env; cd "$2" && "$BASH" -c ". \"\$1\"; config_load_env; echo \"tok=\${REGENT_TRACKER_TOKEN:-unset} hook=\${REGENT_REPORT_WEBHOOK:-unset}\"" _ "$1"' _ "$CONFIG" "$1")
}

name="env files: the project file wins over the global one, the global one fills the rest"
envload
expect_has "tok=proj-tok hook=https://hooks.example.com/global weekly=unset set=REGENT_TRACKER_TOKEN REGENT_REPORT_WEBHOOK"
name="env files: an explicit variable wins over both files (and is not file-derived)"
envload REGENT_TRACKER_TOKEN=from-env
expect_has "tok=from-env hook=https://hooks.example.com/global weekly=unset set=REGENT_REPORT_WEBHOOK"
name="env files: a child process (REGENT_AUTOPILOT_ENV_SET) takes its own project's file, else the global one"
child "$T/other"
expect_has "tok=other-tok hook=https://hooks.example.com/global"
child "$T/third"
expect_has "tok=global-tok hook=https://hooks.example.com/global"
printf 'REGENT_REPORT_WEBHOOK=https://hooks.example.com/global\n' > "$ENVF"
child "$T/third"
expect_has "tok=unset hook=https://hooks.example.com/global"
printf 'REGENT_TRACKER_TOKEN=global-tok\nREGENT_REPORT_WEBHOOK=https://hooks.example.com/global\n' > "$ENVF"

name="env files: REGENT_BUDGET_* in a project file is ignored, with a doctor WARN"
printf 'REGENT_TRACKER_TOKEN=proj-tok\nREGENT_BUDGET_WEEKLY_USD=1\n' > "$PENV"
envload
expect_has "tok=proj-tok hook=https://hooks.example.com/global weekly=unset"
good_conf
run "$(at 0 23 0)" doctor
expect_has "OK project env file $PENV mode 600"
expect_has "WARN  REGENT_BUDGET_WEEKLY_USD in the project env file $PENV is ignored — the global budgets are the machine's"
expect_has "OK REGENT_TRACKER_TOKEN set (from $PENV)"
expect_not "proj-tok"
name="doctor: which file set the token — the global one, the environment"
printf 'REGENT_REPORT_WEBHOOK=https://hooks.example.com/proj\n' > "$PENV"
run "$(at 0 23 0)" doctor
expect_has "OK REGENT_TRACKER_TOKEN set (from $ENVF)"
out=$(cd "$P" && env HOME="$T/userhome" XDG_CONFIG_HOME="$T/userhome/.config" PATH="$T/bin:$PATH" REGENT_TRACKER_TOKEN=tok-env \
  REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$ENVF" REGENT_AUTOPILOT_NOW="$(at 0 23 0)" "$BASH" "$AP" doctor 2>&1)
expect_has "OK REGENT_TRACKER_TOKEN set (from the environment)"
name="doctor: a name in the project file that is none of the runner's secrets → WARN"
printf 'DATABASE_URL=postgres://x\nCLAUDE_CODE_OAUTH_TOKEN=x\n' >> "$PENV"
run "$(at 0 23 0)" doctor
expect_has "WARN  DATABASE_URL in the project env file $PENV is none of the runner's secrets"
expect_not "WARN  CLAUDE_CODE_OAUTH_TOKEN in"
expect_not "WARN  REGENT_REPORT_WEBHOOK in"
name="doctor: a project env file of mode 644 → ERROR"
chmod 644 "$PENV"
run "$(at 0 23 0)" doctor
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) ok; ok ;;
  *) expect_code 1; expect_has "ERROR project env file $PENV mode rw-r--r--, expected 600 (rw-------): chmod 600 $PENV" ;;
esac
rm -f "$PENV" "$T/autopilot.d/other.env"; rmdir "$T/autopilot.d"

# --- usage -----------------------------------------------------------------------------------------------
name="usage: no command or an unknown one → exit 2"
run "$(at 0 23 0)"; expect_code 2
run "$(at 0 23 0)" fly; expect_code 2

echo "autopilot-config.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
