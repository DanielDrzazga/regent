#!/usr/bin/env bash
# config.sh — the autopilot config: reads and validates <SDD directory>/autopilot.conf, loads the secrets file, the
# window.
#
# Sourced by scripts/autopilot.sh (not run on its own). Reads <SDD directory>/autopilot.conf of the current directory
# (SD: dir of .claude/regent.conf, else the sdd_dir plugin option, else ai — lib/regent-conf.sh; a caller that set SD
# keeps it; ai/ below means that directory): lines
# `key = value`, `#` comments (at the line start or after a space). Every key of templates/autopilot.conf.template
# becomes a shell variable CFG_<KEY> (dots and dashes → underscores, upper case: schedule.window →
# CFG_SCHEDULE_WINDOW); a key left out takes the template's default. An unknown key, a malformed line, a duplicate
# key and a value outside its set print `ERROR ai/autopilot.conf:<line> <text>`.
#
# Functions:
#   config_load            parse + validate; sets CFG_*; prints the ERROR lines; returns 0 = valid, 1 = invalid
#   config_dump            `key = value` of every key as loaded (after config_load)
#   config_load_env        exports the KEY=value lines of the project's env file (project_env_file), then of the
#                          global secrets file, when they exist; never executes them. Precedence: an explicit
#                          environment, then the project file, then the global file. The names it set from a file go
#                          into the exported REGENT_AUTOPILOT_ENV_SET (a space list), so a child process (`tick
#                          --all`'s halves, the adapters) treats them as file-derived: its own files set them again,
#                          and one no file of its project sets is unset (another project's value). REGENT_BUDGET_* in
#                          a project file is ignored (machine-wide; doctor WARNs). ENV_ORIGIN: `<name> <file>` lines
#   project_env_file       <dir of the secrets file>/autopilot.d/<project dir name>.env (a convention, no key)
#   in_window <epoch>      0 when <epoch> is inside schedule.window on one of schedule.days
#   window_bounds <epoch>  "<start> <end>" epochs of the window that contains <epoch>, else of the next one
#   shadow_on              0 in shadow mode (scripts/autopilot/shadow.sh)
#   ap_write <what>        the guard of every write outside the autopilot home: 0 live, 97 + ERROR in shadow mode
#   ap_now                 the current epoch (REGENT_AUTOPILOT_NOW overrides)
#   ap_date <epoch> <fmt>  local time of <epoch> through date(1) — GNU (`-d @`) and BSD (`-r`)
#   tracker_mrs            0 when the tracker has merge requests (github, gitlab); 1 otherwise (trello, jira: the
#                          runner pushes the branch and names it — no wip limit, rework, sync, archive or MR checksum)
#   tracker_name           the tracker's name for a message: GitHub, GitLab, Trello, Jira
#   jira_key_ok <key>      0 for a Jira issue key: an upper-case project key, a dash, a number (PROJ-12; any project)
#   candidate_rank <candidates> <values>  the 1-based position of the first candidate one of the values equals
#                          (trimmed, case-insensitive; `off` = none), else 0 — type.<type> and priority
# Environment: REGENT_AUTOPILOT_ENV — the secrets file (default ~/.config/regent/autopilot.env); its directory's
#   autopilot.d/<project dir name>.env — the project's own (docs/autopilot.md#several-projects-on-one-machine);
#   REGENT_AUTOPILOT_ENV_SET — the names a parent process took from env files (set by config_load_env);
#   REGENT_AUTOPILOT_NOW — epoch seconds used as "now" (tests).

if [ -z "${SD:-}" ]; then
  # shellcheck source=../lib/regent-conf.sh
  . "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/regent-conf.sh"
  SD=$(conf_dir 2>/dev/null)
fi
CONFIG_FILE=$SD/autopilot.conf
AUTOPILOT_ENV_FILE=${REGENT_AUTOPILOT_ENV:-${HOME:-/tmp}/.config/regent/autopilot.env}

# key|type|default — the defaults are the values of templates/autopilot.conf.template (a test keeps them equal).
# Types: bool · enum:<a,b,…> · str · nonempty · pct (1–100) · int (≥ 0) · posint (≥ 1) · minutes:<max> (1–max) · usd · window · days ·
# globs (a non-empty comma list of path globs relative to the worktree — scripts/autopilot/paths.sh) · paths (a comma
# list, may be empty, of Read/Edit rule paths: ~/…, /absolute, or relative to the worktree) · hosts (a comma list, may
# be empty, of host names, *.domain, host:port) · url (no spaces, no password in it) · types (a non-empty comma list
# of change types: bugfix, feature, refactor) · size (S, M, L, or empty) · chores (a comma list, may be empty, of idle
# chores: stale, dependency-update) · effort (empty, or a value of claude's --effort: low, medium, high, xhigh, max —
# the list of `claude --help`) · candidates (empty or off, or a comma list without an empty item of ids or names of a
# tracker's lists, statuses or labels — names may hold spaces; tracker-lib.sh status_pick — or, for type.<type> and
# priority, of label names and native values: candidate_rank) · ghproject (empty, or a
# GitHub project: orgs/<org>/<number>, users/<user>/<number> or its URL https://github.com/orgs|users/<owner>/projects/
# <number>, a /views/<n> or a trailing / allowed — tracker-github.sh _gh_project). type.<type> and max_size.<type> exist
# for the three change types only. AP_TYPE_ORDER (not a key): the types in the order of their type.<type> lines in the
# file, then the others in table order — the first one a candidate of which the issue matches wins (select.sh
# issue_type). type.<type> and priority are candidates matched against an issue's labels and its tracker's native
# values (candidate_rank); `off` there is the same as empty (no candidate).
CONFIG_TABLE='enabled|bool|false
autonomy|enum:spec,mr|spec
mode|enum:live,shadow|live
tracker|enum:github,gitlab,trello,jira|gitlab
tracker.host|str|
tracker.project|str|
status.todo|candidates|
status.working|candidates|Doing,In Progress
status.review|candidates|Review,In Review,Code Review
status.parked|candidates|Blocked,On Hold
jira.api|enum:cloud,dc|cloud
jira.issue_type|nonempty|Task
github.project|ghproject|
github.status_field|nonempty|Status
label|nonempty|regent
allowed_authors|str|
priority|candidates|priority:high,priority:medium,priority:low
commands|enum:on,off|on
resume|enum:label,reply|label
comments.retry|enum:every,first,off|every
schedule.window|window|22:00-07:00
schedule.days|days|mon,tue,wed,thu,fri,sat,sun
schedule.outside|enum:off,reduced|off
report|enum:file,tracker,webhook|file
limits.five_hour_stop|pct|85
limits.five_hour_stop_outside|pct|40
limits.weekly_stop|pct|80
limits.snapshot_max_age|posint|900
limits.expire|enum:off,fit,step|off
limits.expire_minutes|minutes:120|30
limits.weekly_expire|enum:off,fit,step|off
limits.weekly_expire_minutes|minutes:360|120
limits.weekly_expire_stop|pct|99
budget.five_hour_usd|usd|15
budget.weekly_usd|usd|150
budget.per_task_usd|usd|25
budget.per_step_usd|usd|8
estimate.propose.S|usd|2.00
estimate.propose.M|usd|4.00
estimate.propose.L|usd|8.00
estimate.apply.S|usd|1.50
estimate.apply.M|usd|1.50
estimate.apply.L|usd|1.50
estimate.verify.S|usd|2.00
estimate.verify.M|usd|3.00
estimate.verify.L|usd|5.00
max_size|enum:S,M,L|M
allowed_types|types|bugfix,feature,refactor
type.bugfix|candidates|bug
type.feature|candidates|
type.refactor|candidates|refactor
max_size.bugfix|size|
max_size.feature|size|
max_size.refactor|size|
wip.max_open_mrs|posint|3
attempts.max|posint|2
base_branch|str|
branch_prefix|nonempty|regent/
setup_cmd|str|
permission_mode|enum:manual,acceptEdits,plan,auto,dontAsk,bypassPermissions|dontAsk
allowed_tools|str|Read,Write,Edit,Grep,Glob,Task,Bash(make:*),Bash(git:*),Bash(npm:*),Bash(ls:*),Bash(cat:*),Bash(wc:*),Bash(head:*),Bash(tail:*),Bash(grep:*),Bash(sort:*),Bash(diff:*),Bash(mkdir:*)
protected_paths|globs|.gitlab-ci.yml,.github/**,Dockerfile*,docker-compose*.yml,.env*,.claude/**,ai/autopilot.conf,ai/docs/**,**/migrations/**
dependencies|enum:park,allow|park
dependency_manifests|globs|package.json,requirements*.txt,pyproject.toml,go.mod,pom.xml,build.gradle*,Cargo.toml,composer.json,Gemfile
db_tasks|enum:park,allow|park
scope|enum:park,warn|park
security_stage|enum:required,conditional|required
denials|enum:park,warn|park
triage|enum:off,leftover,always|leftover
triage.model|nonempty|haiku
triage.budget_usd|usd|0.40
git.push_url|url|
isolation.deny_read|paths|~/.ssh/**,~/.aws/**,~/.config/gcloud/**,~/.kube/**,~/.npmrc,~/.docker/**,~/.git-credentials,~/.netrc,~/.config/gh/**,~/.config/glab-cli/**,**/.env*
isolation.network|hosts|registry.npmjs.org
test_env_file|str|
rework|enum:off,label,auto|label
rework.max_rounds|posint|3
rework.comments|enum:threads,all|threads
sync_base|enum:off,merge|merge
conflicts|enum:park,session|park
archive|enum:off,mr,in-mr|off
split|enum:off,propose,auto|propose
idle.chores|chores|
idle.every_days|posint|7
notify.command|str|
model|str|
effort|effort|
model.S|str|
model.M|str|
model.L|str|
model.propose|str|
model.apply|str|
model.verify|str|
model.rework|str|
model.archive|str|
effort.S|effort|
effort.M|effort|
effort.L|effort|
effort.propose|effort|
effort.apply|effort|
effort.verify|effort|
effort.rework|effort|
effort.archive|effort|'
# the default protected_paths name the autopilot config and the docs in the SDD directory (ai/ in the template)
if [ "$SD" != ai ]; then
  _pp_ai=',ai/autopilot.conf,ai/docs/**,'; _pp_sd=",$SD/autopilot.conf,$SD/docs/**,"
  CONFIG_TABLE=${CONFIG_TABLE/"$_pp_ai"/$_pp_sd}
fi

# One awk pass: the table, then the file. Output: ERROR lines (exit 1) or `CFG_<KEY> <TAB> value` per key.
CONFIG_AWK='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function bad(msg) { print "ERROR " ENVIRON["CFG_PATH"] ":" FNR " " msg; errors++ }
function hhmm(s) { return s ~ /^([01][0-9]|2[0-3]):[0-5][0-9]$/ }
function check(k, v,    t, n, i, a, ok, s) {
  t = type[k]
  if (t == "bool" && v !~ /^(true|false)$/) return "'\''" v "'\'' is not true or false"
  if (t ~ /^enum:/) {
    n = split(substr(t, 6), a, ","); ok = 0
    for (i = 1; i <= n; i++) if (v == a[i]) ok = 1
    if (!ok) { s = substr(t, 6); gsub(/,/, " | ", s); return "'\''" v "'\'' is not one of " s }
  }
  if (t == "nonempty" && v == "") return "must not be empty"
  if (t == "effort" && v !~ /^(low|medium|high|xhigh|max)?$/) return "'\''" v "'\'' is not one of low | medium | high | xhigh | max (empty: no --effort)"
  if (t == "size" && v !~ /^[SML]?$/) return "'\''" v "'\'' is not S, M or L (empty: max_size)"
  if (t == "types") {
    if (v == "") return "names no change type"
    n = split(v, a, ",")
    for (i = 1; i <= n; i++) if (trim(a[i]) !~ /^(bugfix|feature|refactor)$/) return "'\''" trim(a[i]) "'\'' is not a change type (bugfix, feature, refactor)"
  }
  if (t == "candidates" && v != "") {
    n = split(v, a, ",")
    for (i = 1; i <= n; i++) if (trim(a[i]) == "") return "an empty item in the list of candidates"
  }
  if (t == "ghproject" && v != "" && v !~ /^((orgs|users)\/[A-Za-z0-9][A-Za-z0-9-]*\/[1-9][0-9]*|https:\/\/github\.com\/(orgs|users)\/[A-Za-z0-9][A-Za-z0-9-]*\/projects\/[1-9][0-9]*(\/views\/[0-9]+)?\/?)$/)
    return "'\''" v "'\'' is not a GitHub project: orgs/<org>/<number>, users/<user>/<number> or its URL https://github.com/orgs/<org>/projects/<number>"
  if (t == "chores" && v != "") {
    n = split(v, a, ",")
    for (i = 1; i <= n; i++) if (trim(a[i]) !~ /^(stale|dependency-update)$/) return "'\''" trim(a[i]) "'\'' is not an idle chore (stale, dependency-update)"
  }
  if (t == "globs") {
    if (v == "") return "names no glob"
    n = split(v, a, ",")
    for (i = 1; i <= n; i++) {
      s = trim(a[i])
      if (s == "") return "an empty item in the glob list"
      if (s ~ /[ \t]/ || s ~ /^\// || s ~ /(^|\/)\.\.(\/|$)/) return "'\''" s "'\'' is not a glob relative to the worktree (no spaces, no leading /, no ..)"
    }
  }
  if (t == "paths" && v != "") {
    n = split(v, a, ",")
    for (i = 1; i <= n; i++) {
      s = trim(a[i])
      if (s == "") return "an empty item in the path list"
      if (s ~ /[ \t()"\\]/ || s ~ /(^|\/)\.\.(\/|$)/) return "'\''" s "'\'' is not a path pattern (no spaces, quotes, parentheses or ..)"
    }
  }
  if (t == "hosts" && v != "") {
    n = split(v, a, ",")
    for (i = 1; i <= n; i++) {
      s = trim(a[i])
      if (s !~ /^(\*\.)?[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*(:[0-9]+)?$/)
        return "'\''" s "'\'' is not a host name (example.com, *.example.com, host:port)"
    }
  }
  if (t == "url" && v ~ /[ \t]/) return "'\''" v "'\'' has a space"
  if (t == "url" && v ~ /:\/\/[^\/@]*:[^\/@]*@/) return "holds a password — keep the credential in a credential helper, not in the config"
  if (t == "pct" &&(v !~ /^[0-9]+$/ || v + 0 < 1 || v + 0 > 100)) return "'\''" v "'\'' is not a percentage 1-100"
  if (t == "posint" && (v !~ /^[0-9]+$/ || v + 0 < 1)) return "'\''" v "'\'' is not a whole number >= 1"
  if (t ~ /^minutes:/ && (v !~ /^[0-9]+$/ || v + 0 < 1 || v + 0 > substr(t, 9) + 0)) return "'\''" v "'\'' is not a whole number 1-" substr(t, 9)
  if (t == "usd" && v !~ /^[0-9]+(\.[0-9]+)?$/) return "'\''" v "'\'' is not an amount in USD"
  if (t == "window" && !(length(v) == 11 && substr(v, 6, 1) == "-" && hhmm(substr(v, 1, 5)) && hhmm(substr(v, 7, 5))))
    return "'\''" v "'\'' is not HH:MM-HH:MM"
  if (t == "days") {
    if (v == "") return "names no day"
    n = split(v, a, ",")
    for (i = 1; i <= n; i++) if (trim(a[i]) !~ /^(mon|tue|wed|thu|fri|sat|sun)$/) return "'\''" trim(a[i]) "'\'' is not a day name (mon, tue, wed, thu, fri, sat, sun)"
  }
  return ""
}
BEGIN {
  n = split(ENVIRON["CFG_TABLE"], rows, "\n")
  for (i = 1; i <= n; i++) {
    split(rows[i], f, "|"); k = f[1]
    order[++nk] = k; type[k] = f[2]; val[k] = substr(rows[i], length(f[1]) + length(f[2]) + 3)
  }
}
{
  line = $0; sub(/\r$/, "", line)
  if (line ~ /^[ \t]*(#|$)/) next
  if (match(line, /[ \t]#/)) line = substr(line, 1, RSTART - 1)
  i = index(line, "=")
  if (i == 0) { bad("malformed line (expected key = value): " trim(line)); next }
  k = trim(substr(line, 1, i - 1)); v = trim(substr(line, i + 1))
  if (k !~ /^[a-z][A-Za-z0-9_.-]*$/) { bad("malformed key '\''" k "'\''"); next }
  if (!(k in type) && k ~ /^(type|max_size)\./) {
    bad(k ": '\''" substr(k, index(k, ".") + 1) "'\'' is not a change type (bugfix, feature, refactor)"); next }
  if (!(k in type)) { bad("unknown key '\''" k "'\''"); next }
  if (k in seen) { bad("duplicate key '\''" k "'\'' (first on line " seen[k] ")"); next }
  seen[k] = FNR
  msg = check(k, v)
  if (msg != "") { bad(k ": " msg); next }
  if (type[k] == "days" || type[k] == "types" || type[k] == "chores") gsub(/[ \t]/, "", v)
  if (k ~ /^type\./) tord = tord "," substr(k, 6)
  val[k] = v
}
END {
  if (errors) exit 1
  for (i = 1; i <= nk; i++) {
    k = order[i]; name = "CFG_" toupper(k); gsub(/[.-]/, "_", name)
    printf "%s\t%s\t%s\n", name, k, val[k]
    if (k ~ /^type\./ && index(tord ",", "," substr(k, 6) ",") == 0) tord = tord "," substr(k, 6)
  }
  printf "AP_TYPE_ORDER\t-\t%s\n", substr(tord, 2)
}'

config_load() {
  local out name key value
  if [ ! -f "$CONFIG_FILE" ]; then
    echo "ERROR $CONFIG_FILE missing — copy templates/autopilot.conf.template from the plugin and edit it"
    return 1
  fi
  out=$(CFG_TABLE="$CONFIG_TABLE" CFG_PATH="$CONFIG_FILE" awk "$CONFIG_AWK" "$CONFIG_FILE") || {
    printf '%s\n' "$out"; return 1; }
  CONFIG_KEYS=""
  while IFS="$(printf '\t')" read -r name key value; do
    printf -v "$name" '%s' "$value"
    [ "$key" = - ] || CONFIG_KEYS="$CONFIG_KEYS $key"
  done <<EOF
$out
EOF
  return 0
}

config_dump() {
  local key name
  for key in $CONFIG_KEYS; do
    name=CFG_$(printf '%s' "$key" | tr 'a-z.-' 'A-Z__')
    printf '%s = %s\n' "$key" "${!name}"
  done
}

# project_env_file: the project's own env file — next to the global one, under autopilot.d/, named by the project's
# directory (projects.sh keeps that name unique among the projects of a machine)
project_env_file() { printf '%s/autopilot.d/%s.env' "$(dirname "$AUTOPILOT_ENV_FILE")" "$(basename "$(pwd)")"; }

config_load_env() {
  local inherited=" ${REGENT_AUTOPILOT_ENV_SET:-} " now=" " n
  ENV_ORIGIN=""
  _env_file "$(project_env_file)" project
  _env_file "$AUTOPILOT_ENV_FILE" global
  # a name a parent took from a file that no file of this project sets: another project's value, not this one's
  for n in $inherited; do
    case "$n" in [0-9]*|*[!A-Za-z0-9_]*|REGENT_AUTOPILOT_ENV_SET) continue ;; esac
    case "$now" in *" $n "*) ;; *) unset "$n" ;; esac
  done
  now=${now# }; REGENT_AUTOPILOT_ENV_SET=${now% }
  export REGENT_AUTOPILOT_ENV_SET
}

# _env_file <file> <project|global>: config_load_env's reader (its locals inherited and now) — a name an earlier file
# of this load set, or set in the environment and not file-derived (inherited), is kept
_env_file() {
  local f=$1 line name value
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in ''|'#'*) continue ;; esac
    line=${line#export }
    name=${line%%=*}
    case "$name" in ''|[0-9]*|*[!A-Za-z0-9_]*|REGENT_AUTOPILOT_ENV_SET) continue ;; esac
    [ "$name" != "$line" ] || continue
    # the global budgets are the machine's: a project file does not set them
    [ "$2" = project ] && case "$name" in REGENT_BUDGET_*) continue ;; esac
    value=${line#*=}
    case "$value" in \"*\") value=${value#\"}; value=${value%\"} ;; \'*\') value=${value#\'}; value=${value%\'} ;; esac
    case "$now" in *" $name "*) continue ;; esac
    # an explicit environment wins over the files
    if [ -n "${!name+x}" ]; then case "$inherited" in *" $name "*) ;; *) continue ;; esac; fi
    export "$name=$value"
    now="$now$name "
    ENV_ORIGIN="$ENV_ORIGIN$name $f
"
  done < "$f"
}

# tracker_mrs: 0 when the tracker has merge requests — the one test for "no MR here" (select.sh, audit.sh, report.sh,
# doctor) instead of naming Trello or Jira
tracker_mrs() { case "$CFG_TRACKER" in github|gitlab) return 0 ;; esac; return 1; }
tracker_name() {
  case "$CFG_TRACKER" in github) echo GitHub ;; gitlab) echo GitLab ;; trello) echo Trello ;; jira) echo Jira ;; *) echo "$CFG_TRACKER" ;; esac
}

# jira_key_ok <key>: ^[A-Z][A-Z0-9_]*-[1-9][0-9]*$ — the letter sets spelled out, so no locale's collation widens them
JIRA_UP=ABCDEFGHIJKLMNOPQRSTUVWXYZ
jira_key_ok() {
  local p=${1%-*} n=${1##*-}
  [ "$p" != "$1" ] || return 1
  case "$p" in [$JIRA_UP]*) ;; *) return 1 ;; esac
  case "$p" in *[!${JIRA_UP}0123456789_]*) return 1 ;; esac
  case "$n" in [123456789]*) ;; *) return 1 ;; esac
  case "$n" in *[!0123456789]*) return 1 ;; esac
  return 0
}

# candidate_rank <candidates> <values>: the 1-based position of the first candidate (a comma list, the value's order)
# equal to one of <values> (a comma list: an issue's labels, then its native values) — both sides trimmed and compared
# case-insensitively; an empty item is skipped, the whole value `off` names none; 0 when none matches. One rule for
# type.<type> and priority (select.sh issue_type, _priority; queue.sh _split_labels); tracker-lib.sh status_pick
# applies the same rule to a tracker's lists, statuses or labels (and matches an id as it is)
candidate_rank() {
  [ -n "$1" ] && [ "$1" != off ] || { echo 0; return 0; }
  CR_C=$1 CR_V=$2 awk 'function t(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return tolower(s) }
    BEGIN {
      n = split(ENVIRON["CR_V"], a, ","); for (i = 1; i <= n; i++) { s = t(a[i]); if (s != "") have[s] = 1 }
      n = split(ENVIRON["CR_C"], a, ","); for (i = 1; i <= n; i++) { s = t(a[i]); if (s != "" && (s in have)) { print i; exit } }
      print 0
    }' < /dev/null
}

# shadow_on: 0 in shadow mode (AP_SHADOW=1, set read-only by shadow_start in shadow.sh)
shadow_on() { [ "${AP_SHADOW:-0}" = 1 ]; }

# ap_write <what>: every call that writes outside the autopilot home passes it first — 0 in live mode; in shadow mode
# an ERROR on stderr (and a GUARD line in shadow.log), return 97
ap_write() {
  shadow_on || return 0
  echo "ERROR shadow mode: $* refused — a shadow tick writes nothing outside ${AP_HOME:-the autopilot home}" >&2
  [ -n "${SHADOW_DIR:-}" ] && shadow_log "GUARD $* refused"
  return 97
}

ap_now() {
  case "${REGENT_AUTOPILOT_NOW:-}" in
    ''|*[!0-9]*) date +%s ;;
    *) echo "$REGENT_AUTOPILOT_NOW" ;;
  esac
}

ap_date() {
  if [ -z "${AP_DATE_GNU:-}" ]; then
    if date -d @0 +%s >/dev/null 2>&1; then AP_DATE_GNU=1; else AP_DATE_GNU=0; fi
  fi
  if [ "$AP_DATE_GNU" = 1 ]; then date -d "@$1" "+$2"; else date -r "$1" "+$2"; fi
}

# minutes since midnight of HH:MM
_hm_min() { echo $(( 10#${1%%:*} * 60 + 10#${1#*:} )); }

# day_ok <1-7, Monday = 1>: the day is one of schedule.days
_day_ok() {
  local names="mon tue wed thu fri sat sun" i=1 d
  for d in $names; do
    if [ "$i" = "$1" ]; then
      case ",$CFG_SCHEDULE_DAYS," in *",$d,"*) return 0 ;; esac
      return 1
    fi
    i=$((i + 1))
  done
  return 1
}

in_window() {
  local w=$CFG_SCHEDULE_WINDOW s en h m u t
  s=$(_hm_min "${w%-*}"); en=$(_hm_min "${w#*-}")
  set -- $(ap_date "$1" '%H %M %u')
  h=$1; m=$2; u=$3
  t=$(( 10#$h * 60 + 10#$m ))
  if [ "$s" -eq "$en" ]; then _day_ok "$u"; return; fi
  if [ "$s" -lt "$en" ]; then
    [ "$t" -ge "$s" ] && [ "$t" -lt "$en" ] && _day_ok "$u"; return
  fi
  # crossing midnight: before the end the window started the day before
  if [ "$t" -ge "$s" ]; then _day_ok "$u"; return; fi
  if [ "$t" -lt "$en" ]; then _day_ok $(( u == 1 ? 7 : u - 1 )); return; fi
  return 1
}

# _at_clock <epoch> <minutes since midnight>: the epoch moved to that local clock time — a DST change between
# the reference point and <epoch> shifts the clock by up to an hour
_at_clock() {
  local diff
  set -- "$1" "$2" $(ap_date "$1" '%H %M')
  diff=$(( $2 - (10#$3 * 60 + 10#$4) ))
  [ "$diff" -gt 720 ] && diff=$((diff - 1440)); [ "$diff" -lt -720 ] && diff=$((diff + 1440))
  echo $(( $1 + diff * 60 ))
}

window_bounds() {
  local now=$1 w=$CFG_SCHEDULE_WINDOW s en dur mid d start end
  s=$(_hm_min "${w%-*}"); en=$(_hm_min "${w#*-}")
  dur=$(( (en - s + 1440) % 1440 )); [ "$dur" -eq 0 ] && dur=1440
  set -- $(ap_date "$now" '%H %M %S')
  mid=$(( now - 10#$1 * 3600 - 10#$2 * 60 - 10#$3 ))
  for d in -1 0 1 2 3 4 5 6 7 8; do
    start=$(_at_clock $(( mid + d * 86400 + s * 60 )) "$s")
    _day_ok "$(ap_date "$start" '%u')" || continue
    end=$(_at_clock $(( start + dur * 60 )) "$en")
    [ "$end" -gt "$now" ] || continue
    echo "$start $end"; return 0
  done
  return 1
}
