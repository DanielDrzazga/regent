#!/usr/bin/env bash
# projects.sh — one runner for several projects: `tick --all`, `status --all`, `report --all`
# (docs/autopilot.md#several-projects-on-one-machine).
#
# Sourced by scripts/autopilot.sh (not run on its own); runs in any directory. The projects file lists one project per
# line: `<absolute path> <TAB> <priority 1-9>` (1 is the first; spaces in place of the TAB work too), `#` comments and
# blank lines. A path must be a directory with ai/docs/ (an SDD project), each one once, and no two with the same
# directory name (the ledger's and ticks.log's project column). Every project runs in a
# process of its own, in its directory, with its own ai/autopilot.conf — its gate (enabled, the remote stop, the
# commands, the morning report, the window) and its per_task / per_step budgets. The ledger, the snapshot, the kill
# switch and the five-hour / weekly budgets are one for the machine (REGENT_BUDGET_FIVE_HOUR_USD /
# REGENT_BUDGET_WEEKLY_USD in the env file replace the projects' budget.five_hour_usd / budget.weekly_usd).
#
# Functions:
#   projects_load        parse + validate the file → PROJECTS (`priority <TAB> path` lines, by priority, then the file's
#                        order); an invalid line prints `ERROR <file>:<line> <text>`; 1 = invalid
#   cmd_tick_all         `tick --all`: the global lock <autopilot home>/all.lock (stale after 6 h, like a project's);
#                        per project `tick --all-prepare` (its gate and its candidate: select --print; a project in
#                        shadow mode runs its own shadow tick there and is never a candidate; a closed gate leaves
#                        the project out); the kill switch; then the candidates in order — in flight first (class 0:
#                        an issue in flight, its rework or sync, an archive in flight; 1: a new issue, its triage, an
#                        archive of the queue; 2: an idle chore or a leftover triage), then the project's priority,
#                        then the issue's priority rank, then the oldest — and `tick --all-run` in the first one's
#                        project: one step in all. A run half that picked nothing (its TICK line says picked=-) hands
#                        the tick to the next candidate. Ends with `ALL <exit> projects= candidates= winner= picked=
#                        step=`, also in ticks.log (project column `*`)
#   cmd_status_all       `status --all`: the file, the global lock, the kill switch, the budgets; per project its
#                        `status --tracker` and its candidate (select --print); the order of the candidates now
#   cmd_report_all [--window YYYY-MM-DD]
#                        `report --all`: one report, a section per project (each project's `report`, its headings one
#                        level down)
# Environment: REGENT_AUTOPILOT_PROJECTS — the projects file (default ~/.config/regent/autopilot.projects).
# Exit codes (tick --all): those of tick — 0 a step ran, 3 it failed or was parked, 2 the projects file is invalid
#   (also: no step ran and a project ended with 2), 12 no step ran and a project was held back by the limits, 10
#   nothing runnable in any project, 11 every gate closed, the kill switch, or the global lock held.

PROJECTS_FILE=${REGENT_AUTOPILOT_PROJECTS:-${HOME:-/tmp}/.config/regent/autopilot.projects}

projects_load() {
  local out
  PROJECTS=""
  if [ ! -f "$PROJECTS_FILE" ]; then
    echo "ERROR $PROJECTS_FILE missing — one line per project: <absolute path> <TAB> <priority 1-9>"
    return 1
  fi
  out=$(awk -v f="$PROJECTS_FILE" '
    function bad(m) { print "ERROR " f ":" FNR " " m; errors++ }
    {
      l = $0; sub(/\r$/, "", l)
      if (l ~ /^[ \t]*(#|$)/) next
      if (!match(l, /[ \t]+[^ \t]+[ \t]*$/)) { bad("expected <absolute path> <TAB> <priority 1-9>: " l); next }
      p = substr(l, 1, RSTART - 1); pr = substr(l, RSTART); gsub(/[ \t]/, "", pr); sub(/^[ \t]+/, "", p)
      if (pr !~ /^[1-9]$/) { bad("priority '\''" pr "'\'' is not 1-9"); next }
      if (p !~ /^\//) { bad("'\''" p "'\'' is not an absolute path"); next }
      sub(/\/+$/, "", p); if (p == "") p = "/"
      if (p in seen) { bad("'\''" p "'\'' is listed twice (first on line " seen[p] ")"); next }
      # the ledger and ticks.log tell projects apart by the directory name: two of one name would share their spend
      b = p; sub(/^.*\//, "", b)
      if (b in named) { bad("'\''" p "'\'' has the directory name '\''" b "'\'' of line " named[b] " — lines " named[b] " and " FNR " would share their spend in the ledger; rename one directory"); next }
      seen[p] = FNR; named[b] = FNR; print "P\t" FNR "\t" pr "\t" p
    }
    END { exit errors ? 1 : 0 }' "$PROJECTS_FILE")
  local n pr p errs sd
  errs=$(printf '%s\n' "$out" | grep '^ERROR ')
  # the directories: each one an SDD project
  while IFS="$TAB" read -r n pr p; do
    [ -n "$p" ] || continue
    if [ ! -d "$p" ]; then errs=$(printf '%s\nERROR %s' "$errs" "$PROJECTS_FILE:$n '$p' is not a directory")
    elif sd=$(REGENT_SDD_DIR=${AP_SDD_DIR_ENV:-} conf_dir "$p" 2>/dev/null); [ ! -d "$p/$sd/docs" ]; then errs=$(printf '%s\nERROR %s' "$errs" "$PROJECTS_FILE:$n '$p' is not an SDD project (no $sd/docs/ — run /regent:init there)")
    else PROJECTS="$PROJECTS$pr$TAB$p
"; fi
  done <<EOF
$(printf '%s\n' "$out" | sed -n "s/^P$TAB//p")
EOF
  errs=$(printf '%s\n' "$errs" | sed '/^$/d')
  if [ -n "$errs" ]; then printf '%s\n' "$errs" | sort -t : -k2,2n; PROJECTS=""; return 1; fi
  [ -n "$PROJECTS" ] || { echo "ERROR $PROJECTS_FILE lists no project"; return 1; }
  PROJECTS=$(printf '%s' "$PROJECTS" | LC_ALL=C sort -s -t "$TAB" -k1,1n)
  return 0
}

# _in_project <dir> <autopilot.sh arguments…>: the script in a process of its own in the project's directory
_in_project() {
  local d=$1; shift
  # REGENT_SDD_DIR: the caller's own, not this process's — each project resolves its own SDD directory
  (cd "$d" && REGENT_SDD_DIR=${AP_SDD_DIR_ENV:-} "$BASH" "$HERE/autopilot.sh" "$@") < /dev/null
}

# _all_end <code>: the ALL line on stdout and in ticks.log, then exit
_all_end() {
  local line="ALL $1 projects=${ALL_N:-0} candidates=${ALL_C:-0} winner=${ALL_WIN:--} picked=${ALL_KEY:--} step=${ALL_STEP:--}"
  echo "$line"
  if mkdir -p "$AP_HOME" 2>/dev/null; then
    printf '%s * %s\n' "$(ap_date "$(ap_now)" '%Y-%m-%dT%H:%M:%S')" "$line" >> "$AP_HOME/ticks.log"
  fi
  exit "$1"
}

# _class_name <class>: in flight | new | idle (a function: a case inside $( ) breaks the parse of bash 3.2)
_class_name() { case "$1" in 0) echo "in flight" ;; 2) echo idle ;; *) echo new ;; esac; }

# _all_code <codes…>: the exit of a tick --all in which no step ran — 2 before 12 before 10 before 11
_all_code() {
  local c
  for c in 2 12 10; do case " $* " in *" $c "*) echo "$c"; return ;; esac; done
  echo 11
}

cmd_tick_all() {
  local pr p name out rc line codes="" cands key step est cls f
  ALL_N=0; ALL_C=0; ALL_WIN=-; ALL_KEY=-; ALL_STEP=-; LOCK_DIR=""
  projects_load || { echo "INFO tick --all: the projects file is invalid — no project ticks"; exit 2; }
  mkdir -p "$AP_HOME" || { echo "ERROR cannot create $AP_HOME"; exit 2; }
  lock_take "$AP_HOME/all.lock" || _all_end 11
  ALL_TMP=$(mktemp -d "$AP_HOME/all.XXXXXX") || exit 2
  trap 'rm -rf "$LOCK_DIR" "$ALL_TMP"' EXIT
  cands="$ALL_TMP/candidates"; : > "$cands"
  # each project's gate and its best candidate (by priority: its lines read in that order)
  while IFS="$TAB" read -r pr p <&3; do
    [ -n "$p" ] || continue
    ALL_N=$((ALL_N + 1)); name=$(basename "$p")
    echo "== $name (priority $pr): $p"
    _in_project "$p" tick --all-prepare > "$ALL_TMP/out" 2>&1; rc=$?
    grep -v "^CANDIDATE$TAB" "$ALL_TMP/out" | sed 's/^/   /'
    line=$(grep "^CANDIDATE$TAB" "$ALL_TMP/out" | tail -n 1)
    if [ "$rc" = 0 ] && [ -n "$line" ]; then
      ALL_C=$((ALL_C + 1))
      # class, project priority, issue priority, created, the order of the file, key, step, estimate, path
      printf '%s\n' "${line#CANDIDATE$TAB}" | awk -F '\t' -v OFS='\t' -v pr="$pr" -v n="$ALL_N" -v p="$p" \
        '{ print $1, pr, $2, $3, n, $4, $5, $6, p }' >> "$cands"
      set -- $(printf '%s\n' "${line#CANDIDATE$TAB}" | cut -f1,4,5,6)
      echo "   candidate: $2 $3 est=$4 ($(_class_name "$1"))"
    else
      codes="$codes $rc"
    fi
  done 3<<EOF
$PROJECTS
EOF
  if [ -e "$STOP_FILE" ]; then echo "INFO kill switch set ($STOP_FILE) — autopilot.sh resume removes it"; _all_end 11; fi
  [ -s "$cands" ] || _all_end "$(_all_code $codes)"
  LC_ALL=C sort -t "$TAB" -k1,1n -k2,2n -k3,3n -k4,4 -k5,5n "$cands" > "$cands.sorted"
  # one step in all: the first candidate whose run half picks something
  while IFS="$TAB" read -r cls pr f f f key step est p <&3; do
    name=$(basename "$p")
    echo "== run: $name — $key $step (est=$est)"
    _in_project "$p" tick --all-run > "$ALL_TMP/out" 2>&1; rc=$?
    sed 's/^/   /' "$ALL_TMP/out"
    line=$(grep '^TICK ' "$ALL_TMP/out" | tail -n 1)
    case " $line " in
      *" picked=- "*)
        # nothing started there (the queue changed, a lock, the limits): the next candidate
        codes="$codes $rc"
        [ "$rc" = 11 ] && [ -e "$STOP_FILE" ] && _all_end 11
        continue ;;
    esac
    ALL_WIN=$name
    ALL_KEY=$(printf '%s\n' "$line" | sed -n 's/.* picked=\([^ ]*\).*/\1/p'); ALL_STEP=$(printf '%s\n' "$line" | sed -n 's/.* step=\([^ ]*\).*/\1/p')
    _all_end "$rc"
  done 3< "$cands.sorted"
  _all_end "$(_all_code $codes)"
}

cmd_status_all() {
  local pr p name line b5 b7 lock="$AP_HOME/all.lock" holder ord
  projects_load || exit 2
  config_load_env
  echo "projects file: $PROJECTS_FILE"
  if holder=$(lock_holder "$lock"); then echo "tick --all lock: held by $holder"; else echo "tick --all lock: free"; fi
  if [ -e "$STOP_FILE" ]; then echo "kill switch: on ($STOP_FILE)"; else echo "kill switch: off"; fi
  b5=${REGENT_BUDGET_FIVE_HOUR_USD:-}; b7=${REGENT_BUDGET_WEEKLY_USD:-}
  # no quote character inside ${…:-…} in double quotes: bash reads it as an open quote ("bad substitution")
  echo "budgets: five hours ${b5:+\$$b5 (REGENT_BUDGET_FIVE_HOUR_USD, every project)}${b5:-budget.five_hour_usd of each project} · weekly ${b7:+\$$b7 (REGENT_BUDGET_WEEKLY_USD, every project)}${b7:-budget.weekly_usd of each project}"
  ord=$(mktemp "${TMPDIR:-/tmp}/autopilot-status-all.XXXXXX") || exit 2
  while IFS="$TAB" read -r pr p <&3; do
    [ -n "$p" ] || continue
    name=$(basename "$p")
    echo
    echo "== $name (priority $pr): $p"
    _in_project "$p" status --tracker 2>&1 | sed 's/^/   /'
    line=$(_in_project "$p" select --print 2>/dev/null)
    if [ -n "$line" ]; then
      echo "   candidate: $(printf '%s\n' "$line" | cut -f4,5,6 | tr '\t' ' ')"
      printf '%s\n' "$line" | awk -F '\t' -v OFS='\t' -v pr="$pr" -v n="$name" '{ print $1, pr, $2, $3, n, $4, $5 }' \
        >> "$ord"
    else
      echo "   candidate: none"
    fi
  done 3<<EOF
$PROJECTS
EOF
  echo
  echo "order now (in flight, project priority, issue priority, age — tick --all runs the first):"
  LC_ALL=C sort -t "$TAB" -k1,1n -k2,2n -k3,3n -k4,4 "$ord" \
    | awk -F '\t' '{ printf "  %d. %s %s %s\n", NR, $5, $6, $7 } END { if (!NR) print "  (no candidate)" }'
  rm -f "$ord"
}

cmd_report_all() {
  local a args="" pr p name out
  for a in "$@"; do [ "$a" = --all ] || args="$args $a"; done
  projects_load || exit 2
  echo "# Regent autopilot · every project of $(hostname 2>/dev/null || echo this host)"
  while IFS="$TAB" read -r pr p <&3; do
    [ -n "$p" ] || continue
    name=$(basename "$p")
    # $args: --window and its date (or nothing), checked by each project's report
    out=$(_in_project "$p" report $args 2>&1)
    echo
    case "$out" in
      "# "*) printf '%s\n' "$out" | sed -e 's/^## /### /' -e 's/^# /## /' ;;
      "Regent autopilot · "*) printf '## %s\n' "$out" ;;
      *) printf '## %s (priority %s)\n\n%s\n' "$name" "$pr" "$out" ;;
    esac
  done 3<<EOF
$PROJECTS
EOF
  return 0
}
