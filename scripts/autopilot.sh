#!/usr/bin/env bash
# autopilot.sh — Regent autopilot: runs the SDD cycle unattended on opted-in tracker issues (docs/autopilot.md).
#
# Configured by ai/autopilot.conf (templates/autopilot.conf.template), secrets in ~/.config/regent/autopilot.env.
# The OS scheduler runs `tick` every few minutes; each tick passes a gate and the limits, picks at most one step
# of one issue, runs it and acts on the tracker (scripts/autopilot/select.sh). `step` runs one step by hand.
#
# Usage (in the project root):  bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot.sh <command>
#   doctor   check the config, the tools (jq, curl, git, claude), the Claude Code version (older than
#            CLAUDE_MIN_VERSION, or no version in `claude --version`: WARN), the env file mode (600), the tracker
#            settings and token, the SDD project; the paths (the worktree root under a .claude/ directory: ERROR, the
#            project root under one: WARN) and ai/ ignored by git (ERROR naming the file and line); the bot account
#            (whoami, the token can `list` the project's issues, whoami not in allowed_authors, the base branch closed
#            to its direct push: ERROR in autonomy = mr, WARN in spec or unknown), ai/autopilot.conf not
#            world-writable, the Bash sandbox on this platform, test_env_file, the git credential (REGENT_GIT_TOKEN not
#            set, or a credential helper still configured: WARN), the model routing keys that are set (`OK model
#            routing: off` without any), the sha256 tool of the audit checksum (none: WARN); lines `OK|WARN|ERROR <text>`
#            and `RESULT: …`
#   tick [--shadow]  the gate, in this order: config valid → enabled → kill switch (here only with commands = off or
#            in shadow mode) → the remote stop (an open issue labeled regent-stop by an allowed author sets the kill
#            switch; the check failing → exit 2) → lock (one tick per project at a time; a lock older than 6 h is
#            stale) → the /regent comment commands (scripts/autopilot/commands.sh) → kill switch → the morning report
#            (below) → window. Inside
#            schedule.window: AUTOPILOT_PHASE=window; outside it: exit 11 with schedule.outside = off,
#            AUTOPILOT_PHASE=outside with reduced. Then the limits
#            (scripts/autopilot/limits.sh): a probe when the snapshot is stale, the USD the next step may cost (with
#            limits.expire, the expiring window's factor 1.0 and, with step, one step per five-hour reset past the
#            five-hour stop: the marker expire.used is written after the pick, before the step; with
#            limits.weekly_expire the same factor before the weekly reset and, with step, limits.weekly_expire_stop in
#            place of limits.weekly_stop).
#            Then the queue (an issue whose Blocked by lines name an open issue waits: scripts/autopilot/queue.sh;
#            with nothing runnable, an idle chore of idle.chores) and the choice (`PICK …` / `SKIP …` lines; at $0 only the runner's free steps), the
#            claim of a new issue, the step, and its outcome on the tracker: comment, push, MR, labels. Ends with
#            `TICK <exit> phase= picked= step= outcome= spent= remaining= foreign=`, also appended to ticks.log
#            (with the PICK line before it). Shadow mode (mode = shadow, or `tick --shadow` for this tick): no probe,
#            the shadow ledger instead of the real one, and after the PICK line nothing but the shadow state and
#            shadow.log under <autopilot home>/shadow/ (scripts/autopilot/shadow.sh); the outcome is `shadow`
#            The first live tick after a window ended (once per window, the marker <project>-<sum>/report.last) first
#            writes the morning report <autopilot home>/reports/<project>-<date>.md and delivers it by `report` in
#            ai/autopilot.conf (scripts/autopilot/report.sh); a failed delivery never changes the exit code and is
#            retried by the next ticks (report.pending: 15 min, 1 h, 4 h, then given up)
#   tick --all  (any directory) one tick over every project of the projects file (scripts/autopilot/projects.sh): the
#            global lock, per project `tick --all-prepare` in its directory (its gate, as above, then its candidate:
#            select --print; a shadow project runs its own shadow tick there), the kill switch, then `tick --all-run` in
#            the project of the first candidate — in flight first, then the project's priority, the issue's priority,
#            the oldest: one step in all. Ends with `ALL <exit> projects= candidates= winner= picked= step=`
#   select --print  the project's best candidate now as one TSV line (class 0 in flight · 1 new · 2 idle, priority
#            rank, created, key, step, estimate) or nothing; no gate, no side effect (select.sh select_print)
#   status --all, report --all [--window YYYY-MM-DD]   every project of the projects file: each one's `status --tracker` and
#            candidate and the order now; one morning report with a section per project
#   report [--window YYYY-MM-DD]   the morning report of the window that starts on that day (default: the last
#            window that ended) on stdout: needs you, delivered, in progress, failed, spend, limits, next
#   insights [--since YYYY-MM-DD]   the trends of this project on this host: the last 7 days (or since that day) next to the
#            same length before — deliveries, cost, first verify passed, stops for a person, denied calls (insights.sh)
#   shadow-report [--since YYYY-MM-DD]   per window of the shadow log: the steps that would have run, the issues
#            that would have reached an MR, the estimated spend against both budgets, the ticks blocked by limits
#   shadow-reset   removes the project's shadow state, ledger and log
#   audit <key>  the summary of the issue's audit log (scripts/autopilot/audit.sh) — the live log of this host's
#            worktree, else the copy stored at the last MR or parking under <autopilot home>/audit/: sessions, tool
#            calls per tool, distinct Bash commands, files written
#   audit verify <key> [<sha256>]  checks a delivery's audit checksum (docs/autopilot.md#audit-log): without a
#            checksum the one in the `Log: sha256` line of the MR of the branch the newest <key>.sums line names (tracker
#            mr-body; Trello, Jira: pass the checksum), then its .sums line, the sha256 of the first <bytes> bytes of the
#            stored log (`INFO the log has grown by <m> lines` after later steps) and, the MR read, its "What autopilot
#            ran" summary against the log's; lines `OK|INFO|MISMATCH|ERROR <text>`
#   estimates  per command, size and model (the PICK line's model=, none: default): the estimate at pick time (PICK
#            lines of ticks.log) against the actual spend; a ratio outside 0.7–1.5 over ≥ 5 samples of the model the
#            current route gives that command and size prints `SUGGEST …` with a new default and its key
#            (`estimate.<command>.<size>` in ai/autopilot.conf)
#   limits  the snapshot (age, both windows), the ledger sums against the budgets, the remaining USD and the
#            reason, the expire line (limits.expire, the minutes to the five-hour reset; limits.weekly_expire on: one for
#            the weekly reset too); runs no probe
#   status [--tracker]   offline (files only, no tracker call): a `state:` line (the board strip's label), enabled,
#            autonomy, the phase now, the current or next window, the kill switch, the lock holder, the limits (snapshot
#            and ledger, no probe), what waits for a person (`waiting for you (n)`: issue, kind, step, since when, why, what
#            to do — from the snapshot human.tsv of the last live tick and archive.parked), what is blocked and in review.
#            --tracker: the first lines, then (a tracker `list`) each runnable issue: `issue <key>: type= autonomy=
#            max_size=` — its change type, its effective autonomy and its size ceiling (docs/autopilot.md#per-issue)
#   step <key> <change> [--approved] [--type feature|bugfix|refactor] [--autonomy spec|mr] [--tasks <n>] [--size S|M|L]
#            [--issue <file>] [--rework <round> --review <file> --ci <file>] [--dry-run]
#            one cycle step of issue <key> in its worktree (scripts/autopilot/step.sh): the kill switch, the lock,
#            the limits, the worktree, the next step read from disk, the session or the runner step, the judgement;
#            prints `OUTCOME <advanced|needs-human|failed|limit|retry|stopped|spec-review|deliver> <step> <report-file>`
#            (stopped: the kill switch ended the session).
#            --approved: the issue carries regent-approved · --type: propose's --type (bugfix, refactor) and the
#            size ceiling max_size.<type> · --autonomy: lowers the config's · --size: the size of the model route
#            (model.<S|M|L>, effort.<S|M|L>; default the Size of tasks.md, else M; tick passes the pick's) ·
#            --issue: copied to .autopilot/issue.md ·
#            --rework <round> --review <file> --ci <file>: starts a rework round (the mr-comments lines and the ci-log
#            output of the MR; `tick` passes them — docs/autopilot.md#review-and-ci-feedback) ·
#            --dry-run: the worktree, the next step, the route and the command line; runs nothing
#   triage <key> [--post]   the read-only triage session of one issue on demand (docs/autopilot.md#triage), also
#            with triage = off or a size label on it: config → env file → shadow mode refused → kill switch → lock →
#            limits (triage.budget_usd must fit) → the key in the tick's queue (the opt-in label, an allowed author or
#            a split child); prints the session's lines, the result JSON, `OUTCOME <advanced|needs-human|failed|limit|
#            stopped> triage <report>` and `TRIAGE <key> <outcome> spent=<usd>` (also in ticks.log; the spend is in the
#            ledger under its own tick id). No tracker write and no triage-failed entry, unless --post: labels and
#            comment as a tick
#   schedule print|install|remove [--every MIN]   the OS job that runs `tick` every MIN minutes (default 15)
#            whatever the window says — the tick's gate decides (scripts/autopilot/schedule.sh). print: macOS the
#            launchd plist and the launchctl bootstrap command, Linux the systemd user service + timer and a crontab
#            line, Git Bash the schtasks command · install / remove: macOS (launchd) and Linux (systemd user units);
#            install again after a plugin update (the job runs the plugin's absolute path) · --all: one job running
#            `tick --all`, no working directory
#   schedule loop [--every MIN] [--all]   no OS job: runs `tick` (or `tick --all`) every MIN minutes in the
#            foreground, the output appended to schedule.log — a container or a machine without launchd and systemd;
#            start it detached (setsid nohup … &) and again after a restart or a plugin update
#   stop    set the kill switch (every tick exits 11 until resume)
#   resume   remove the kill switch
# Environment: REGENT_AUTOPILOT_HOME — state directory (default ~/.cache/regent/autopilot): STOP, ledger.tsv,
#   limit-until, ticks.log, <project>-<sum>/lock; REGENT_LIMITS_FILE — the rate-limit snapshot (~/.cache/regent/limits.json);
#   REGENT_AUTOPILOT_ENV — the secrets file (default ~/.config/regent/autopilot.env); a project's own next to it,
#   autopilot.d/<project dir name>.env, wins over it (an explicit environment wins over both; config.sh);
#   REGENT_AUTOPILOT_NOW — epoch seconds used as "now" (tests); REGENT_AUTOPILOT_STEP_TIMEOUT — seconds before a
#   step's session is killed (default 10800); REGENT_AUTOPILOT_STOP_POLL — seconds between two looks at the kill
#   switch while a session runs (default 30); REGENT_AUTOPILOT_BOARD_EVERY — seconds between two builds of the
#   project's board while a session runs (default 180); REGENT_AUTOPILOT_PLUGIN_DIR — passed to claude as --plugin-dir;
#   REGENT_AUTOPILOT_HOST — the host name in the claim comments (default: hostname);
#   REGENT_GIT_TOKEN, REGENT_GIT_USER — (env file) the runner's own git credential for the push host: no machine
#   credential helper, none for the sessions (docs/autopilot.md#bot-account; doctor reports either way);
#   REGENT_REPORT_WEBHOOK — the morning report's webhook URL (report = webhook; env file);
#   REGENT_AUTOPILOT_PROJECTS — the projects file of --all (default ~/.config/regent/autopilot.projects);
#   REGENT_BUDGET_FIVE_HOUR_USD, REGENT_BUDGET_WEEKLY_USD — (env file) replace budget.five_hour_usd / budget.weekly_usd
#   of every project when set (scripts/autopilot/limits.sh); not an amount → every tick exits 2;
#   REGENT_AUTOPILOT_LEDGER_KEEP_DAYS — days of ledger lines the daily prune keeps as they are (default 35, at least
#   8); REGENT_AUTOPILOT_TICK — set by tick and triage (`<epoch>-<pid>`): the ledger's 7th column, their spent=.
#   REGENT_AUTOPILOT_EXPIRE — set to 1 by tick only: the step allowance of limits.expire = step (unset by step,
#   triage, select and limits). REGENT_NOTIFY_COMMAND — notify.command, set in the env file it wins over the conf;
#   REGENT_NOTIFY_TIMEOUT — seconds a notification may run (default 30) (scripts/autopilot/notify.sh).
# Exit codes (tick): 0 a step ran · 10 nothing runnable, or a claim lost to another host · 11 disabled, kill
#   switch (also a remote stop, or a session it stopped), outside the window or locked · 12 limits (nothing fits the
#   remaining USD) · 2 usage, config or tracker error (also the remote stop check) · 3 the step failed, was parked
#   or will be retried.
#   step: 0 advanced, approved, spec-review or deliver · 3 needs-human, failed or retry · 12 limits · 11 kill switch
#   (also a session it stopped) or locked · 2 usage, config or worktree error.
#   triage: 0 ready · 3 not ready or failed · 12 limits · 11 kill switch or locked · 2 usage, config, shadow mode, a key
#   outside the queue, a tracker error (with --post: _triage_act's code).
#   tick --shadow / mode = shadow: 0 a step would have run, the others as above.
#   tick --all: as tick (the winner's code); no step ran → 2 before 12 before 10 before 11 of the projects' codes; 2
#   also an invalid projects file, 11 also the global lock. select --print: 0 a line, 10, 12, 2 as tick.
#   schedule: 0 done, 1 the scheduler command failed, 2 usage, config error or no install on this OS.
#   doctor: 0 no ERROR, 1 ERRORs. status, limits, stop, resume, shadow-reset, estimates: 0, or 2 on a config error
#   (status, limits, estimates); shadow-report, report: 0, 2 on a usage or config error. audit: 0, 1 no log, 2 usage.
#   audit verify: 0 every check OK · 1 a MISMATCH, no log or no record · 2 usage, config or tracker error (also Trello
#   or Jira without a checksum, no sha256 tool).

set -u
umask 077
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# SD: the SDD directory of this project (dir of .claude/regent.conf, else the sdd_dir plugin option, else ai —
# lib/regent-conf.sh): the autopilot config (<SD>/autopilot.conf) and every change, spec and docs path of the runner
# start with it. Exported as REGENT_SDD_DIR, so the adapters, sdd-check, the sessions and their hooks resolve the same
# one in a worktree without .claude/regent.conf (LOCAL mode) or this directory's plugin options. AP_SDD_DIR_ENV: the
# caller's own REGENT_SDD_DIR, what tick --all passes on to each project (projects.sh)
. "$HERE/lib/regent-conf.sh"
AP_SDD_DIR_ENV=${REGENT_SDD_DIR:-}
SD=$(conf_dir 2>/dev/null)
export REGENT_SDD_DIR=$SD
. "$HERE/autopilot/config.sh"

LOCK_STALE=21600
# the Claude Code release that honors sandbox.network.strictAllowlist (E4's reading of the sandbox docs, not a
# measurement — doctor reports an older one as a WARN)
CLAUDE_MIN_VERSION=2.1.219

usage() { awk 'NR > 1 && !/^#/ { exit } NR > 1' "$0" | sed -E 's/^# ?//'; exit 2; }

AP_HOME=${REGENT_AUTOPILOT_HOME:-${HOME:-/tmp}/.cache/regent/autopilot}
. "$HERE/autopilot/limits.sh"
STOP_FILE="$AP_HOME/STOP"
. "$HERE/autopilot/paths.sh"
. "$HERE/autopilot/step.sh"
. "$HERE/autopilot/rules.sh"
. "$HERE/autopilot/denials.sh"
. "$HERE/autopilot/select.sh"
. "$HERE/autopilot/queue.sh"
. "$HERE/autopilot/commands.sh"
. "$HERE/autopilot/shadow.sh"
. "$HERE/autopilot/schedule.sh"
. "$HERE/autopilot/report.sh"
. "$HERE/autopilot/attention.sh"
. "$HERE/autopilot/notify.sh"
. "$HERE/autopilot/audit.sh"
. "$HERE/autopilot/projects.sh"
. "$HERE/autopilot/insights.sh"
project_dir() { echo "$AP_HOME/$(basename "$(pwd)")-$(pwd | cksum | cut -d' ' -f1)"; }
fmt_time() { ap_date "$1" '%Y-%m-%d %H:%M'; }

# write <file> <text> through a temp file + mv
write_file() { printf '%s\n' "$2" > "$1.tmp.$$" && mv "$1.tmp.$$" "$1"; }

# --- lock ------------------------------------------------------------------------------------------------
# A mkdir lock per project; `owner` inside holds "<host> <pid> <epoch>". Stale after LOCK_STALE seconds
# (by the owner's epoch, or by the directory's age when a tick died before writing it).
lock_holder() {
  local lock=$1 h p e
  [ -d "$lock" ] || return 1
  if read -r h p e < "$lock/owner" 2>/dev/null; then
    echo "$h pid $p since $(fmt_time "$e")"
  else
    echo "unknown (no owner file)"
  fi
}
lock_stale() {
  local lock=$1 h p e
  if read -r h p e < "$lock/owner" 2>/dev/null && [ -n "${e:-}" ] && [ "$e" -eq "$e" ] 2>/dev/null; then
    [ $(( $(ap_now) - e )) -ge "$LOCK_STALE" ]
  else
    [ -n "$(find "$lock" -maxdepth 0 -mmin +$((LOCK_STALE / 60)) 2>/dev/null)" ]
  fi
}
lock_acquire() {
  local pd
  pd=$(project_dir)
  mkdir -p "$pd" || { echo "ERROR cannot create $pd"; exit 2; }
  lock_take "$pd/lock"
}
# lock_take <lock dir>: the project's lock, or tick --all's <autopilot home>/all.lock
lock_take() {
  local lock=$1
  if [ -d "$lock" ] && lock_stale "$lock"; then
    echo "WARN  stale lock removed ($(lock_holder "$lock"))"
    rm -rf "$lock"
  fi
  if ! mkdir "$lock" 2>/dev/null; then
    echo "INFO locked by $(lock_holder "$lock")"
    return 1
  fi
  LOCK_DIR=$lock
  trap 'rm -rf "$LOCK_DIR"' EXIT
  write_file "$lock/owner" "$(hostname 2>/dev/null || echo host) $$ $(ap_now)"
}

# --- phase -----------------------------------------------------------------------------------------------
# window | outside (schedule.outside = reduced) | off (outside, schedule.outside = off)
phase_at() {
  if in_window "$1"; then echo window
  elif [ "$CFG_SCHEDULE_OUTSIDE" = reduced ]; then echo outside
  else echo off
  fi
}

# --- commands --------------------------------------------------------------------------------------------
# _log_line <line…>: appends lines to ticks.log with the local time and the project
_log_line() {
  local l t p
  mkdir -p "$AP_HOME" 2>/dev/null || return 0
  t=$(ap_date "$(ap_now)" '%Y-%m-%dT%H:%M:%S'); p=$(basename "$(pwd)")
  for l in "$@"; do printf '%s %s %s\n' "$t" "$p" "$l"; done >> "$AP_HOME/ticks.log"
}

# tick_end <code>: the summary line on stdout and in ticks.log (with the time and the project) — in shadow mode in
# shadow.log, after a `BLOCK <reason>` line for exit 12 — then exit. spent: this project's ledger lines whose 7th
# column is this tick's id (REGENT_AUTOPILOT_TICK) (_ledger_read)
tick_end() {
  local code=$1 spent rem=- line why lock
  spent=$(_tick_spent)
  if [ "$TICK_CFG" = 1 ]; then limits_check; rem=$LIMITS_REMAINING; fi
  line="TICK $code phase=$TICK_PHASE picked=$TICK_KEY step=$TICK_STEP outcome=$TICK_OUTCOME spent=$spent remaining=$rem foreign=$FOREIGN"
  echo "$line"
  if shadow_on; then
    if [ "$code" = 12 ]; then
      why=no-fit; [ "$rem" != - ] && _ge 0 "$rem" && why=$LIMITS_REASON
      shadow_log "BLOCK $why remaining=$rem"
    fi
    shadow_log "$line"
  else
    _log_line "$line"
  fi
  attn_end "$code"
  # the board as this tick leaves it (step.sh board_build), for a tick that held the project's lock. After the lock is
  # gone: the board's strip reads it, and would show a running tick until the next one
  if [ -n "$LOCK_DIR" ] && board_on; then
    lock=$LOCK_DIR; LOCK_DIR=""; rm -rf "$lock"
    board_build
  fi
  exit "$code"
}

# _tick_spent: the sum of this project's ledger lines whose 7th column is REGENT_AUTOPILOT_TICK (two decimals)
_tick_spent() {
  _ledger_read | LC_ALL=C awk -F '\t' -v p="$(basename "$(pwd)")" -v t="${REGENT_AUTOPILOT_TICK:-}" \
    '$2 == p && t != "" && $7 == t { s += $5 } END { printf "%.2f", s }'
}

_limits_line() {
  if [ -n "$LIMITS_UNTIL" ]; then echo "INFO limits: $LIMITS_REASON — no step until $(fmt_time "$LIMITS_UNTIL")"
  else echo "INFO limits: $LIMITS_REASON — no step until the spend leaves the window"; fi
}

# _expire_info: ` (expiring window: resets HH:MM, factor 1.0[, one step past the five-hour stop])` after limits_check
# in the expiring window (limits.expire, limits.sh), else nothing
# — and the same for the expiring weekly window (limits.weekly_expire)
_expire_info() {
  if [ -n "${LIMITS_WEEKLY:-}" ]; then
    printf ' (expiring weekly window: resets %s, factor %s%s)' "$(ap_date "$SNAP_SD_RESET" '%H:%M')" "$LIMITS_FIT" \
      "$( [ "$LIMITS_WEEKLY" = step ] && echo ", past limits.weekly_stop up to $WEEKLY_STOP%")"
  fi
  [ -n "${LIMITS_EXPIRE:-}" ] || return 0
  printf ' (expiring window: resets %s, factor %s%s)' "$(ap_date "$EXPIRE_RESET" '%H:%M')" "$LIMITS_FIT" \
    "$( [ "$LIMITS_EXPIRE" = step ] && echo ', one step past the five-hour stop')"
}

# remote_stop: the remote kill switch — an open issue labeled regent-stop by an allowed author writes the kill switch
# file (a running session's watchdog sees it within REGENT_AUTOPILOT_STOP_POLL s) → 11. One API call; when it fails
# the tick cannot know whether it should stop, so it does not work → 2. 0: no stop
remote_stop() {
  local out key author
  if ! out=$(trk labeled "$L_STOP"); then
    echo "ERROR the $L_STOP check failed (tracker labeled) — no work this tick: autopilot does not run when it cannot ask whether to stop"
    return 2
  fi
  while IFS="$TAB" read -r key author; do
    [ -n "$key" ] || continue
    if _author_ok "$author"; then
      mkdir -p "$AP_HOME" && write_file "$STOP_FILE" "stopped $(fmt_time "$(ap_now)") by the $L_STOP label on issue $key ($author)"
      echo "INFO remote stop: issue $key carries $L_STOP (by $author) — kill switch set; remove the label and run autopilot.sh resume"
      return 11
    fi
    echo "INFO $L_STOP on issue $key ignored: $author is not in allowed_authors"
  done <<EOF
$out
EOF
  return 0
}

# cmd_tick [--shadow | --all-prepare | --all-run]: the last two are tick --all's halves of a project's tick (projects.sh)
# — prepare: the gate (with the remote stop, the commands and the morning report), the probe, the limits and
# select_print, ending with `CANDIDATE <TAB> <select --print line>` and no TICK line when it found one; run: the gate
# without those three, then the choice and the step as a plain tick
cmd_tick() {
  local now phase rc sel line cmd_rc=0 part=""
  TICK_PHASE=-; TICK_KEY=-; TICK_STEP=-; TICK_OUTCOME=-; FOREIGN=0; TICK_CFG=0; LOCK_DIR=""
  # the tick id: the 7th column of every ledger line this tick and its step record (tick_end's spent=)
  REGENT_AUTOPILOT_TICK="$(ap_now)-$$"; export REGENT_AUTOPILOT_TICK
  # only a tick may take the step allowance of limits.expire = step or pass limits.weekly_stop with limits.weekly_expire
  # = step (limits.sh): `step` and `triage` by hand never do
  REGENT_AUTOPILOT_EXPIRE=1; export REGENT_AUTOPILOT_EXPIRE
  case "${1:-}" in
    --shadow) shadow_start || exit 2 ;;
    --all-prepare) part=prepare ;;
    --all-run) part=run ;;
  esac
  config_load || tick_end 2
  TICK_CFG=1
  if [ "$CFG_MODE" = shadow ] && ! shadow_on; then shadow_start || tick_end 2; fi
  # tick --all: a project in shadow mode runs its whole shadow tick in the prepare half — never a candidate
  if shadow_on && [ -n "$part" ]; then
    [ "$part" = run ] && { echo "INFO shadow mode: no real step for tick --all"; tick_end 10; }
    part=""
  fi
  shadow_on && echo "INFO shadow mode: nothing is written outside $SHADOW_DIR (no tracker write, no git write, no claude)"
  config_load_env
  limits_budgets_check || tick_end 2
  # REGENT_GIT_TOKEN: the runner's git calls authenticate with it, no machine helper (step.sh runner_git_auth)
  runner_git_auth || tick_end 2
  [ "$CFG_ENABLED" = true ] || { echo "INFO disabled (enabled = false in $CONFIG_FILE)"; tick_end 11; }
  # the kill switch: at once, unless the comment commands (and their /regent resume) are read below
  if [ -e "$STOP_FILE" ] && { [ "$CFG_COMMANDS" = off ] || shadow_on || [ "$part" = run ]; }; then
    echo "INFO kill switch set ($STOP_FILE) — autopilot.sh resume removes it"; tick_end 11
  fi
  # tick --all's run half: the prepare half of this tick read the remote stop, the commands and the report already
  if [ "$part" != run ]; then remote_stop; case $? in 0) ;; 11) tick_end 11 ;; *) tick_end 2 ;; esac; fi
  now=$(ap_now)
  phase=$(phase_at "$now")
  # the TICK line: phase=- for a tick that ends at the kill switch, the window's phase from the lock on
  TICK_PHASE=$phase
  lock_acquire || tick_end 11
  TICK_TMP=$(mktemp -d "$(project_dir)/tick.XXXXXX") || tick_end 2
  trap 'rm -rf "$LOCK_DIR" "$TICK_TMP"' EXIT
  # the ledger's daily prune (limits.sh): the first live tick of the day past its lock; the shadow ledger stays
  shadow_on || limits_prune
  # from here on this tick keeps human.tsv (attention.sh): a live tick only, never shadow mode
  shadow_on || ATTN_WRITE=1
  # /regent commands in comments (commands.sh): before the kill switch, the window and the choice of work
  # a tracker error here ends the tick after the morning report (which notes a failed list) — no work without it
  if [ "$part" != run ]; then commands_run; cmd_rc=$?; fi
  [ -e "$STOP_FILE" ] && { echo "INFO kill switch set ($STOP_FILE) — autopilot.sh resume or /regent resume removes it"; TICK_PHASE=-; tick_end 11; }
  # the first live tick after a window ended writes its morning report (report.sh) — under the lock, after the
  # kill switch, in any phase; report_build uses a TICK_TMP of its own. Otherwise a failed delivery whose next try has
  # come is sent again (report.pending); a newer window's report gives the pending one up
  if [ "$part" != run ]; then
    if report_due "$now"; then
      report_drop_pending "$(ap_date "$REPORT_START" '%Y-%m-%d')"
      sel=$TICK_TMP; report_run; TICK_TMP=$sel; FOREIGN=0
    else
      report_retry "$now"
    fi
  fi
  [ "$cmd_rc" = 0 ] || tick_end 2
  if [ "$phase" = off ]; then
    echo "INFO outside the window $CFG_SCHEDULE_WINDOW ($CFG_SCHEDULE_DAYS), schedule.outside = off"
    attn_outside
    tick_end 11
  fi
  export AUTOPILOT_PHASE=$phase
  echo "INFO gate passed (phase=$AUTOPILOT_PHASE)"
  # resume = reply: a person's answer puts a parked issue back in the queue (commands.sh)
  if [ "$part" != run ]; then resume_run || tick_end 2; fi
  if shadow_on; then echo "INFO probe skipped (shadow mode): the snapshot as it is"
  elif [ "$part" != run ]; then limits_probe; fi
  limits_check
  # at 0 only the runner's own steps (spec-review, approve, park, deliver) can be picked: they cost nothing
  if _ge 0 "$LIMITS_REMAINING"; then _limits_line; else echo "INFO limits: \$$LIMITS_REMAINING may be spent$(_expire_info)"; fi
  if [ "$part" = prepare ]; then
    # the candidate without a side effect (select --print); the run half picks again and logs the PICK line
    SELECT_PREPARE=1
    select_print > "$TICK_TMP/candidate" 2> "$TICK_TMP/select.err"; rc=$?
    cat "$TICK_TMP/select.err"
    case "$rc" in
      0) printf 'CANDIDATE\t%s\n' "$(cat "$TICK_TMP/candidate")"; attn_end 0; exit 0 ;;
      2) tick_end 2 ;;
      12) _limits_line; tick_end 12 ;;
      *) echo "INFO nothing runnable"; tick_end 10 ;;
    esac
  fi
  sel="$TICK_TMP/select.out"
  select_next > "$sel"; rc=$?
  cat "$sel"
  # the decision into the log: live — the PICK line (its est= feeds `estimates`) into ticks.log; shadow — PICK and
  # SKIP into shadow.log
  while IFS= read -r line; do
    case "$line" in
      PICK\ *) if shadow_on; then shadow_log "$line"; else _log_line "$line"; fi ;;
      SKIP\ *) shadow_on && shadow_log "$line" ;;
    esac
  done < "$sel"
  case "$rc" in
    0) ;;
    2) tick_end 2 ;;
    *)
      if [ "$SELECT_BUDGET" = 1 ] || _ge 0 "$LIMITS_REMAINING"; then _limits_line; tick_end 12; fi
      echo "INFO nothing runnable"
      tick_end 10 ;;
  esac
  # limits.expire = step: a pick that needs the step allowance takes it before the step — once per five-hour reset on
  # this machine (limits.sh limits_expire_take; shadow mode: the shadow dir's marker). A prepare half never gets here
  if [ "${PICK_EXPIRE:-}" = step ]; then
    limits_expire_take "$REGENT_AUTOPILOT_TICK" || { echo "ERROR cannot write $EXPIRE_FILE — no step past the five-hour stop"; tick_end 2; }
    echo "INFO expire: the extra step past the five-hour stop, for the reset at $(fmt_time "$EXPIRE_RESET") ($EXPIRE_FILE)"
  fi
  if shadow_on; then shadow_run; tick_end $?; fi
  select_run; rc=$?
  tick_end "$rc"
}

cmd_report() {
  config_load || exit 2
  config_load_env
  report_cmd "$@"
}

cmd_insights() {
  config_load || exit 2
  insights_cmd "$@"
}

cmd_shadow_report() {
  config_load || exit 2
  config_load_env
  shadow_report "$@"
}

cmd_limits() {
  config_load || exit 2
  config_load_env
  unset REGENT_AUTOPILOT_EXPIRE
  limits_budgets_check
  phase=$(phase_at "$(ap_now)")
  [ "$phase" = window ] || phase=outside
  AUTOPILOT_PHASE=$phase limits_report
}

# select --print: the project's best candidate now (select.sh select_print) on stdout — no gate, no lock, no probe, and
# nothing written: no tracker write, no answers file, no claim, no cache, no git fetch, no file in the autopilot home
cmd_select() {
  local phase rc
  [ $# -eq 1 ] && [ "$1" = --print ] || usage
  config_load >&2 || exit 2
  config_load_env
  unset REGENT_AUTOPILOT_EXPIRE
  limits_budgets_check >&2 || exit 2
  phase=$(phase_at "$(ap_now)")
  [ "$phase" = window ] || phase=outside
  export AUTOPILOT_PHASE=$phase
  limits_check
  TICK_TMP=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-select.XXXXXX") || exit 2
  trap 'rm -rf "$TICK_TMP"' EXIT
  select_print; rc=$?
  exit "$rc"
}

# step: the manual entry to one cycle step (tick calls step_run the same way). No window check — a person
# started it — but the kill switch, the lock and the limits hold.
cmd_step() {
  local a dry=0 phase
  [ $# -ge 2 ] || usage
  for a in "$@"; do [ "$a" = --dry-run ] && dry=1; done
  config_load || exit 2
  config_load_env
  # by hand: never past the five-hour or weekly stop (only a tick may: limits.expire, limits.weekly_expire = step)
  unset REGENT_AUTOPILOT_EXPIRE
  runner_git_auth || exit 2
  if [ "$dry" = 0 ] && [ -e "$STOP_FILE" ]; then echo "INFO kill switch set ($STOP_FILE) — autopilot.sh resume removes it"; exit 11; fi
  phase=$(phase_at "$(ap_now)")
  [ "$phase" = window ] || phase=outside
  export AUTOPILOT_PHASE=$phase
  if [ "$dry" = 0 ]; then lock_acquire || exit 11; fi
  step_run "$@"
  exit $?
}

# triage <key> [--post]: the triage of one issue on demand (docs/autopilot.md#triage) — even with triage = off and a
# size label already on the issue. The tick's checks it needs, in order: config, env file, shadow mode refused, the
# kill switch, the project lock, the limits (below triage.budget_usd → 12), the key in select_queue's queue (the
# tick's filter); then trk show, triage_run (step.sh) and, with --post, _triage_act (select.sh) — labels and comment
# as a tick. Without --post nothing is written on the tracker and triage-failed stays. A tick id of its own
# (REGENT_AUTOPILOT_TICK) marks the sessions' ledger lines: the `TRIAGE <key> <outcome> spent=<usd>` line, printed and
# appended to ticks.log
cmd_triage() {
  local key="" post=0 a phase rc line outcome=- spent
  for a in "$@"; do
    case "$a" in
      --post) post=1 ;;
      -*) usage ;;
      *) [ -z "$key" ] || usage; key=$a ;;
    esac
  done
  [ -n "$key" ] || usage
  config_load || exit 2
  config_load_env
  unset REGENT_AUTOPILOT_EXPIRE
  limits_budgets_check || exit 2
  runner_git_auth || exit 2
  if [ "$CFG_MODE" = shadow ]; then echo "ERROR triage spends; not in shadow mode"; exit 2; fi
  if [ -e "$STOP_FILE" ]; then echo "INFO kill switch set ($STOP_FILE) — autopilot.sh resume removes it"; exit 11; fi
  phase=$(phase_at "$(ap_now)")
  [ "$phase" = window ] || phase=outside
  export AUTOPILOT_PHASE=$phase
  lock_acquire || exit 11
  REGENT_AUTOPILOT_TICK="$(ap_now)-$$"; export REGENT_AUTOPILOT_TICK
  limits_check
  if ! _ge "$LIMITS_REMAINING" "$CFG_TRIAGE_BUDGET_USD"; then
    echo "INFO limits: \$$LIMITS_REMAINING may be spent${LIMITS_REASON:+ ($LIMITS_REASON)} — below triage.budget_usd \$$CFG_TRIAGE_BUDGET_USD, no triage"
    exit 12
  fi
  TICK_TMP=$(mktemp -d "$(project_dir)/triage.XXXXXX") || exit 2
  trap 'rm -rf "$LOCK_DIR" "$TICK_TMP"' EXIT
  if ! select_queue > "$TICK_TMP/skips" 2>&1; then cat "$TICK_TMP/skips"; exit 2; fi
  if ! awk -F '\t' -v k="$key" '$4 == k { f = 1 } END { exit !f }' "$QUEUE"; then
    echo "ERROR $key is not an opted-in issue of an allowed author"
    grep "^SKIP $key " "$TICK_TMP/skips" | sed 's/^/INFO the queue: /'
    exit 2
  fi
  PICK_KEY=$key
  trk show "$key" > "$TICK_TMP/issue.md" || exit 2
  triage_run "$key" "$TICK_TMP/issue.md" > "$TICK_TMP/out" 2>&1; rc=$?
  grep -v '^OUTCOME ' "$TICK_TMP/out"
  [ -z "${TRIAGE_JSON:-}" ] || cat "$TRIAGE_JSON"
  line=$(awk '$1 == "OUTCOME"' "$TICK_TMP/out" | tail -n 1)
  if [ -n "$line" ]; then echo "$line"; outcome=$(printf '%s\n' "$line" | awk '{ print $2 }'); fi
  spent=$(_tick_spent)
  echo "TRIAGE $key $outcome spent=$spent"
  _log_line "TRIAGE $key $outcome spent=$spent"
  if [ -z "$line" ]; then case "$rc" in 11|12) exit "$rc" ;; *) exit 2 ;; esac; fi
  if [ "$post" = 1 ]; then
    set -- $line
    _triage_act "$2" "$4"
    exit $?
  fi
  case "$outcome" in advanced) exit 0 ;; needs-human|failed) exit 3 ;; limit) exit 12 ;; stopped) exit 11 ;; esac
  exit 2
}

# cmd_status [--tracker]: offline by default — the config, the phase, the limits (files only: the snapshot and the ledger,
# no probe) and what waits for a person (human.tsv, archive.parked); no call to the tracker. --tracker: the first lines and
# the runnable issues, which ask the tracker (`status --all` uses it)
cmd_status() {
  local now b lock holder tracker=0
  [ "${1:-}" != --tracker ] || tracker=1
  config_load || exit 2
  config_load_env
  now=$(ap_now)
  if [ "$tracker" = 0 ]; then _status_state "$now"; echo "state: $ST_LABEL — $ST_DETAIL"; fi
  echo "enabled: $CFG_ENABLED"
  echo "autonomy: $CFG_AUTONOMY"
  echo "mode: $CFG_MODE"
  echo "phase: $(phase_at "$now")"
  echo "window: $CFG_SCHEDULE_WINDOW on $CFG_SCHEDULE_DAYS (outside: $CFG_SCHEDULE_OUTSIDE)"
  if b=$(window_bounds "$now"); then
    set -- $b
    if [ "$1" -le "$now" ]; then echo "current window: $(fmt_time "$1") - $(fmt_time "$2")"
    else echo "next window: $(fmt_time "$1") - $(fmt_time "$2")"; fi
  fi
  if [ -e "$STOP_FILE" ]; then echo "kill switch: on ($STOP_FILE)"; else echo "kill switch: off"; fi
  lock="$(project_dir)/lock"
  if holder=$(lock_holder "$lock"); then echo "lock: held by $holder"; else echo "lock: free"; fi
  if [ "$tracker" = 1 ]; then _status_issues; else _status_offline; fi
}

# _status_when <epoch> <now>: HH:MM on the day of now, else YYYY-MM-DD HH:MM (autopilotWhen of templates/dashboard-lib.js)
_status_when() {
  local t n
  [ "$1" -gt 0 ] 2>/dev/null || return 0
  t=$(fmt_time "$1"); n=$(fmt_time "$2")
  if [ "${t%% *}" = "${n%% *}" ]; then echo "${t#* }"; else echo "$t"; fi
}

# _status_date <epoch>: YYYY-MM-DD HH:MM, `-` for none
_status_date() { if [ "${1:-0}" -gt 0 ] 2>/dev/null; then fmt_time "$1"; else echo -; fi; }

# _status_state <now>: ST_LABEL and ST_DETAIL by the rule of autopilotState (templates/dashboard-lib.js), in its order:
# stopped → waiting for you (idle, something counted, not in shadow mode) → waiting for the window → limits → shadow →
# working; otherwise the detail ends with " · N waiting for you". Also sets ST_HDR (`at qat idle` of human.tsv), ST_ITEMS
# (its rows and archive.parked's), ST_COUNT and ST_REVIEW
_status_state() {
  local now=$1 pd stop kind cnt=0 rev=0 idle=0 hu=0 lp wb w0 w1 off=0 lim="" limtext="" at="" waiting="" tick="" h p e bits
  pd=$(project_dir)
  ST_TICK=""
  ST_HDR=$(attn_header "$pd"); ST_ITEMS=$(attn_items "$pd")
  while IFS="$TAB" read -r kind _; do
    case "$kind" in
      needs-human|failed|approve|blocked-unknown|archive|archive-conflict) cnt=$((cnt + 1)) ;;
      review|archive-review) rev=$((rev + 1)) ;;
    esac
  done <<EOF
$ST_ITEMS
EOF
  ST_COUNT=$cnt; ST_REVIEW=$rev
  if [ -n "$ST_HDR" ] || [ -n "$ST_ITEMS" ]; then hu=1; fi
  [ -z "$ST_HDR" ] || idle=$(printf '%s' "$ST_HDR" | cut -f3)
  if [ -e "$STOP_FILE" ]; then
    stop=$(head -n 1 "$STOP_FILE" 2>/dev/null | tr -d '\000-\010\013-\037\177' | tr '\t' ' ')
    ST_LABEL=Stopped; ST_DETAIL="${stop:-the kill switch is set} · autopilot.sh resume removes it"; return 0
  fi
  if [ "$CFG_ENABLED" != true ]; then ST_LABEL=Stopped; ST_DETAIL="enabled = false in $CONFIG_FILE"; return 0; fi
  wb=$(window_bounds "$now") || wb="0 0"; w0=${wb% *}; w1=${wb#* }
  # the limits of the phase a tick would run in: off (outside the window, no reduced work) waits for the window's own
  if [ "$w0" -le "$now" ] && [ "$now" -lt "$w1" ]; then lp=window
  elif [ "$CFG_SCHEDULE_OUTSIDE" = reduced ]; then lp=outside
  else lp=window; off=1; fi
  # inside the window with what only a tick may do (limits.expire, limits.weekly_expire = step)
  [ "$lp$off" = window0 ] && ST_TICK=1
  AUTOPILOT_PHASE=$lp REGENT_AUTOPILOT_EXPIRE=$ST_TICK limits_check
  if [ -n "$LIMITS_REASON" ] && [ "$LIMITS_REASON" != ok ] && { [ -z "$LIMITS_UNTIL" ] || [ "$LIMITS_UNTIL" -gt "$now" ]; }; then
    lim=1
    case "$LIMITS_REASON" in
      limit-hit) limtext="a step hit the usage limit" ;;
      five-hour) limtext="the account's 5-hour use is past its stop" ;;
      weekly) limtext="the account's weekly use is past its stop" ;;
      budget-5h) limtext="the 5-hour budget is spent" ;;
      budget-week) limtext="the weekly budget is spent" ;;
      *) limtext=$LIMITS_REASON ;;
    esac
  fi
  if [ "$hu" = 1 ] && [ "$cnt" -gt 0 ]; then waiting=" · $cnt waiting for you"; fi
  if [ "$off" = 1 ]; then
    if [ "$w0" -gt "$now" ]; then at=$(_status_when "$w0" "$now"); else at=$(printf '%s' "$CFG_SCHEDULE_WINDOW" | cut -c1-5); fi
  fi
  if [ "$hu" = 1 ] && [ "$idle" = 1 ] && [ "$cnt" -gt 0 ] && [ "$CFG_MODE" != shadow ]; then
    bits="nothing else to run"
    if [ "$off" = 1 ]; then bits="$bits · $([ -n "$at" ] && echo "window opens at $at" || echo "outside schedule.window")"; fi
    if [ -n "$lim" ]; then bits="$bits · limits${LIMITS_UNTIL:+ until $(_status_when "$LIMITS_UNTIL" "$now")}: $limtext"; fi
    if [ "$rev" -gt 0 ]; then bits="$bits · $rev in review"; fi
    ST_LABEL="Waiting for you · $cnt"; ST_DETAIL=$bits; return 0
  fi
  if [ "$off" = 1 ]; then
    ST_LABEL="Waiting for the window"
    ST_DETAIL=$([ -n "$at" ] && echo "opens at $at" || echo "outside schedule.window")
    if [ -n "$lim" ] && [ -n "$LIMITS_UNTIL" ] && [ "$LIMITS_UNTIL" -gt "$w0" ]; then
      ST_DETAIL="$ST_DETAIL; then limits until $(_status_when "$LIMITS_UNTIL" "$now"): $limtext"
    fi
    ST_DETAIL="$ST_DETAIL$waiting"; return 0
  fi
  if [ -n "$lim" ]; then
    ST_LABEL="Limits${LIMITS_UNTIL:+ until $(_status_when "$LIMITS_UNTIL" "$now")}"; ST_DETAIL="$limtext$waiting"; return 0
  fi
  if [ -f "$pd/lock/owner" ] && { read -r h p e < "$pd/lock/owner"; } 2>/dev/null; then
    tick="a tick is running since $(_status_when "$e" "$now")${h:+ on $h}"
  fi
  if [ "$CFG_MODE" = shadow ]; then
    ST_LABEL=Shadow; ST_DETAIL="${tick:-each tick logs what it would do and writes nothing else}$waiting"; return 0
  fi
  ST_LABEL=Working; ST_DETAIL="${tick:-one step per tick while the window is open}$waiting"
}

# _status_offline: the rest of `status` after _status_state, from files only — the limits (snapshot and ledger, no probe),
# what waits for a person, what is blocked and in review
_status_offline() {
  local kind key step since reason todo url title at b5 b7 s5 s7 n
  set -- $(_ledger_sums); s5=$1; s7=$2
  _budgets; b5=$B5; b7=$B7
  AUTOPILOT_PHASE=window REGENT_AUTOPILOT_EXPIRE=$ST_TICK limits_check
  if [ "$LIMITS_REASON" = ok ]; then echo "limits: ok — remaining \$$LIMITS_REMAINING (spent \$$s5 of \$$b5 in 5 h, \$$s7 of \$$b7 in 7 days)"
  else echo "limits: $LIMITS_REASON${LIMITS_UNTIL:+, no step until $(fmt_time "$LIMITS_UNTIL")} — remaining \$$LIMITS_REMAINING (spent \$$s5 of \$$b5 in 5 h, \$$s7 of \$$b7 in 7 days)"; fi
  if [ "$ST_TICK" = 1 ] && AUTOPILOT_PHASE=window REGENT_AUTOPILOT_EXPIRE=1 limits_weekly_expiring; then
    echo "expiring weekly window open until $(fmt_time "$SNAP_SD_RESET") (limits.weekly_expire = $CFG_LIMITS_WEEKLY_EXPIRE, weekly stop $WEEKLY_STOP%)"
  fi
  if [ -n "$ST_HDR" ]; then
    at=$(fmt_time "$(printf '%s' "$ST_HDR" | cut -f1)")
    if [ "$ST_COUNT" -gt 0 ]; then echo "waiting for you ($ST_COUNT) — as of $at:"; else echo "waiting for you (0) — as of $at"; fi
  else
    echo "waiting for you: unknown — no tick has read the tracker yet (status --tracker asks it)"
    [ "$ST_COUNT" -eq 0 ] || echo "waiting for you ($ST_COUNT) — only archive.parked is known:"
  fi
  while IFS="$TAB" read -r kind key step since reason todo url title; do
    case "$kind" in needs-human|failed|approve|blocked-unknown|archive|archive-conflict) ;; *) continue ;; esac
    printf '  %s %s %s since %s — %s\n' "$key" "$kind" "$step" "$(_status_date "$since")" "$reason"
    printf '      → %s%s\n' "$todo" "$([ "$url" = - ] || printf ' %s' "$url")"
  done <<EOF
$ST_ITEMS
EOF
  n=$(printf '%s\n' "$ST_ITEMS" | awk -F '\t' '$1 == "blocked"' | wc -l | tr -d ' ')
  if [ "$n" -gt 0 ]; then
    echo "blocked ($n):"
    while IFS="$TAB" read -r kind key step since reason todo url title; do
      [ "$kind" = blocked ] || continue
      printf '  %s since %s — %s\n' "$key" "$(_status_date "$since")" "$reason"
    done <<EOF
$ST_ITEMS
EOF
  fi
  if [ "$ST_REVIEW" -gt 0 ]; then
    echo "in review ($ST_REVIEW):"
    while IFS="$TAB" read -r kind key step since reason todo url title; do
      case "$kind" in review|archive-review) ;; *) continue ;; esac
      printf '  %s — %s%s\n' "$key" "$title" "$([ "$url" = - ] || printf ' %s' "$url")"
    done <<EOF
$ST_ITEMS
EOF
  fi
  echo "runnable issues: autopilot.sh status --tracker (asks the tracker)"
}

# _status_issues: the runnable issues (select_queue) with the type, the effective autonomy and the size ceiling
_status_issues() {
  local cls prio created key labels title change native ty n=0
  [ -n "$CFG_TRACKER_PROJECT" ] || { echo "issues: - (tracker.project not set)"; return 0; }
  config_load_env
  TICK_TMP=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-status.XXXXXX") || return 0
  if ! select_queue > "$TICK_TMP/skips" 2>&1; then
    echo "issues: the tracker's list failed — $(tail -n 1 "$TICK_TMP/skips")"; rm -rf "$TICK_TMP"; return 0
  fi
  while IFS="$TAB" read -r cls prio created key labels title change native; do
    [ -n "$key" ] || continue
    n=$((n + 1)); ty=$(issue_type "$labels" "$native")
    printf 'issue %s: type=%s autonomy=%s max_size=%s%s — %s\n' "$key" "$ty" "$(issue_autonomy "$labels")" \
      "$(issue_max_size "$ty")" "$([ "$cls" = 0 ] && echo ' (in flight)')" "$title"
  done < "$QUEUE"
  # what a person took out with regent-skip, so a forgotten label is seen
  grep "^SKIP [^ ]* $L_SKIP " "$TICK_TMP/skips"
  echo "runnable issues: $n ($(grep -c '^SKIP ' "$TICK_TMP/skips" | tr -d ' ') skipped, $FOREIGN of a foreign author)"
  rm -rf "$TICK_TMP"
}

cmd_stop() {
  mkdir -p "$AP_HOME" || { echo "ERROR cannot create $AP_HOME"; exit 2; }
  write_file "$STOP_FILE" "stopped $(fmt_time "$(ap_now)") by ${USER:-?}"
  echo "INFO kill switch set: $STOP_FILE — every tick exits 11 until autopilot.sh resume"
}

cmd_resume() {
  if [ -e "$STOP_FILE" ]; then rm -f "$STOP_FILE"; echo "INFO kill switch removed"
  else echo "INFO kill switch was not set"; fi
}

# the doctor's E4 checks (docs/autopilot.md#bot-account, #isolation); ok / warn / err come from cmd_doctor
_doctor_files() {
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; esac
  if [ "$(ls -l "$CONFIG_FILE" | cut -c9)" = w ]; then err "$CONFIG_FILE is world-writable: chmod o-w $CONFIG_FILE"
  else ok "$CONFIG_FILE not world-writable"; fi
}

# _trk <verb> …: the tracker adapter; its stdout in TRK_OUT, its first stderr line in TRK_ERR
_trk() {
  local e rc
  TRK_OUT=""; TRK_ERR=""
  e=$(mktemp "${TMPDIR:-/tmp}/regent-doctor.XXXXXX") || return 1
  TRK_OUT=$(bash "$HERE/autopilot/tracker-$CFG_TRACKER.sh" "$@" 2>"$e" < /dev/null); rc=$?
  TRK_ERR=$(head -n 1 "$e"); rm -f "$e"
  return "$rc"
}

# server-side protection: the token's user, not an allowed author; the base branch closed to its direct pushes
_doctor_server() {
  local me base p a
  [ -n "${REGENT_TRACKER_TOKEN:-}" ] || return 0
  [ "$CFG_TRACKER" != trello ] || [ -n "${REGENT_TRELLO_KEY:-}" ] || return 0
  [ "$CFG_TRACKER:$CFG_JIRA_API" != jira:cloud ] || [ -n "${REGENT_JIRA_EMAIL:-}" ] || return 0
  _trk whoami; me=$TRK_OUT
  if [ -z "$me" ]; then err "the tracker token does not answer whoami: ${TRK_ERR:-no login}"; return 0; fi
  ok "tracker token user: $me"
  # read access to this project: whoami proves the token valid, not that it can read the project's issues
  if _trk list; then
    ok "tracker list: $(printf '%s\n' "$TRK_OUT" | grep -c . | tr -d ' ') open issues carry the label $CFG_LABEL"
  else
    err "the tracker token cannot list the issues of $CFG_TRACKER_PROJECT: ${TRK_ERR:-no answer}"
  fi
  a=$(printf '%s' "$me" | tr 'A-Z' 'a-z')
  case ",$(printf '%s' "$CFG_ALLOWED_AUTHORS" | tr 'A-Z' 'a-z' | tr -d ' ')," in
    *",$a,"*) err "the token's user $me is in allowed_authors — the runner's account could opt its own issues in; use a separate bot account (docs/autopilot.md#bot-account)" ;;
  esac
  base=$(_base_branch)
  if [ -z "$base" ]; then warn "base branch unknown (base_branch empty, no origin HEAD) — its protection is not checked"; return 0; fi
  if _trk base-protected "$base"; then p=$TRK_OUT; else p=unknown; fi
  case "$p" in
    yes) ok "base branch $base: $me cannot push to it directly (server-side protection)" ;;
    no)
      if [ "$CFG_AUTONOMY" = mr ]; then err "base branch $base is open to a direct push by $me — protect it on the server (docs/autopilot.md#bot-account)"
      else warn "base branch $base is open to a direct push by $me — protect it before autonomy = mr (docs/autopilot.md#bot-account)"; fi ;;
    *) warn "base branch $base: protection unknown (the token cannot read it${TRK_ERR:+: $TRK_ERR}) — check it on the server" ;;
  esac
}

# isolation: the Bash sandbox per platform (Claude Code's own sandbox — not emulated where it does not run)
_doctor_isolation() {
  local t f
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) warn "isolation: Claude Code's Bash sandbox does not run on native Windows — Bash commands run without the network and write limits (the Read/Edit deny rules still apply); run autopilot in WSL2" ;;
    Linux)
      for t in bwrap socat; do
        if command -v "$t" >/dev/null 2>&1; then ok "isolation: $t on PATH (Bash sandbox)"
        else err "isolation: $t not on PATH — the Bash sandbox needs bubblewrap and socat; a session refuses to start without them"; fi
      done ;;
    *) ok "isolation: Bash sandbox (macOS Seatbelt), network: ${CFG_ISOLATION_NETWORK:-no host}" ;;
  esac
  if [ -n "$CFG_TEST_ENV_FILE" ]; then
    f=$(test_env_path)
    if [ -r "$f" ]; then ok "test_env_file $f readable"; else err "test_env_file $f not readable"; fi
  fi
  [ -z "$CFG_GIT_PUSH_URL" ] || ok "pushes go to git.push_url $CFG_GIT_PUSH_URL"
}

# _ver_lt <a> <b>: 0 when version X.Y.Z <a> is older than <b>
_ver_lt() {
  LC_ALL=C awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, ".")
    for (i = 1; i <= 3; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 }
    exit 1 }'
}

# the Claude Code version: the first X.Y.Z of `claude --version`. CLAUDE_MIN_VERSION comes from reading the sandbox
# docs (E4), not from a measurement — an older version is a WARN, not an ERROR
_doctor_claude() {
  local o v
  o=$(claude --version 2>/dev/null < /dev/null)
  v=$(printf '%s\n' "$o" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1)
  if [ -z "$v" ]; then
    warn "claude --version printed no version ($(printf '%s\n' "$o" | head -n 1 | cut -c1-80)) — the sandbox's strict network allow-list needs Claude Code $CLAUDE_MIN_VERSION or later"
  elif _ver_lt "$v" "$CLAUDE_MIN_VERSION"; then
    warn "Claude Code $v is older than $CLAUDE_MIN_VERSION — the sandbox's network allow-list may not be strict there (a minimum read from the docs, not measured); update Claude Code"
  else
    ok "Claude Code $v (at least $CLAUDE_MIN_VERSION: the sandbox's strict network allow-list)"
  fi
}

# the paths: Claude Code denies writes under any .claude/ path, and the skills cannot commit an ignored ai/
_doctor_paths() {
  local wt src
  wt="$(project_dir)/wt"
  case "$wt/" in
    */.claude/*) err "autopilot's worktrees are under a .claude/ directory ($wt) — Claude Code denies every write there; set REGENT_AUTOPILOT_HOME elsewhere" ;;
    *) ok "worktrees under $wt" ;;
  esac
  case "$(pwd)/" in
    */.claude/*) warn "the project root $(pwd) is under a .claude/ directory — Claude Code denies writes there, to interactive sessions too" ;;
  esac
  # rc 0 ignored, 1 not ignored, 128 not a git repository (nothing to say)
  git check-ignore -q --no-index "$SD/changes/_doctor/proposal.md" 2>/dev/null < /dev/null
  case $? in
    0)
      # -v: <source>:<line>:<pattern> <TAB> <path>
      src=$(git check-ignore -v --no-index "$SD/changes/_doctor/proposal.md" 2>/dev/null < /dev/null | cut -f1 \
        | sed -E 's/^(.*):([0-9]+):.*$/\1:\2/')
      err "$SD/ is ignored by ${src:-a git exclude} — the skills cannot commit new artifacts; remove the pattern (a global excludes file counts)" ;;
    1) ok "$SD/ not ignored by git" ;;
  esac
}

# _doctor_mode <what> <file>: an env file must be mode 600 (not checked on Windows)
_doctor_mode() {
  local mode
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) ok "$1 $2 (mode not checked on Windows)" ;;
    *)
      mode=$(ls -l "$2" | cut -c2-10)
      if [ "$mode" = "rw-------" ]; then ok "$1 $2 mode 600"
      else err "$1 $2 mode $mode, expected 600 (rw-------): chmod 600 $2"; fi ;;
  esac
}

# the project's own env file (config.sh project_env_file): its mode; REGENT_BUDGET_* ignored there (machine-wide); a
# name that is none of the runner's secrets (step.sh RUNNER_SECRETS) nor the Claude login reaches the sessions
_doctor_project_env() {
  local n names
  _doctor_mode "project env file" "$1"
  names=$(sed -n -e 's/^export //' -e 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$1" | sort -u)
  for n in $names; do
    case "$n" in
      REGENT_BUDGET_*) warn "$n in the project env file $1 is ignored — the global budgets are the machine's; set it in $AUTOPILOT_ENV_FILE" ;;
      CLAUDE_CODE_OAUTH_TOKEN) ;;
      *) case " $RUNNER_SECRETS " in
           *" $n "*) ;;
           *) warn "$n in the project env file $1 is none of the runner's secrets — the sessions and the project's code see it" ;;
         esac ;;
    esac
  done
}

# _env_origin <name>: the file config_load_env took the name from (ENV_ORIGIN), else "the environment"
_env_origin() {
  local f
  f=$(printf '%s' "${ENV_ORIGIN:-}" | awk -v n="$1" '$1 == n { sub(/^[^ ]* /, ""); print; exit }')
  printf '%s' "${f:-the environment}"
}

# the git credential of the pushes (docs/autopilot.md#bot-account): REGENT_GIT_TOKEN through the runner's own helper,
# and no helper left that a session could ask
_doctor_git() {
  local h sh
  if [ -z "${REGENT_GIT_TOKEN:-}" ]; then
    warn "REGENT_GIT_TOKEN not set — pushes use this machine's git credential helpers, which a session's git can ask too (docs/autopilot.md#isolation)"
    return 0
  fi
  if [ -z "${REGENT_GIT_USER:-}" ] && ! tracker_mrs; then
    err "REGENT_GIT_TOKEN is set but REGENT_GIT_USER is not — tracker $CFG_TRACKER: set the git host's user name in the env file"
  fi
  sh=$(_git_push_host)
  if [ -n "$sh" ]; then ok "pushes authenticate with REGENT_GIT_TOKEN on ${sh#* } only (no machine credential helper)"
  else warn "REGENT_GIT_TOKEN is set, but the push URL (git.push_url, else origin) is not an http(s) URL — the token is not used"; fi
  h=$(git config --get-regexp '^credential\..*helper$' 2>/dev/null | awk 'NF > 1 { print $1 }' | sort -u | paste -sd, -)
  [ -z "$h" ] || warn "a credential helper is still configured ($h) — sessions can ask it with git credential fill; remove it"
}

# _doctor_jira: the Jira checks beyond the common ones (docs/autopilot.md#tracker-api-calls) — the opt-in label has
# no space (a type.* or priority candidate may: it can match the issue type or the priority, never a label), jira.api
# fits the host, jira.issue_type is one of the project's (createmeta; unreadable → WARN)
_doctor_jira() {
  local h types
  case "$CFG_LABEL" in *[[:space:]]*) err "label '$CFG_LABEL' has a space — a Jira label cannot" ;; esac
  h=${CFG_TRACKER_HOST%%/*}; h=${h%%:*}
  if [ -n "$h" ]; then
    case "$h" in
      *.atlassian.net) [ "$CFG_JIRA_API" != dc ] || warn "jira.api = dc on $h — an Atlassian Cloud site answers REST v3: set jira.api = cloud" ;;
      *) [ "$CFG_JIRA_API" != cloud ] || warn "jira.api = cloud on $h, which is not *.atlassian.net — a Data Center / Server site needs jira.api = dc" ;;
    esac
  fi
  if [ -n "${REGENT_TRACKER_TOKEN:-}" ] && { [ "$CFG_JIRA_API" = dc ] || [ -n "${REGENT_JIRA_EMAIL:-}" ]; } && [ -n "$h" ]; then
    if _trk issue-types; then
      types=$(printf '%s\n' "$TRK_OUT" | grep . | paste -sd, - | sed 's/,/, /g')
      if printf '%s\n' "$TRK_OUT" | grep -qixF -- "$CFG_JIRA_ISSUE_TYPE"; then ok "jira.issue_type $CFG_JIRA_ISSUE_TYPE: an issue type of $CFG_TRACKER_PROJECT"
      else warn "jira.issue_type '$CFG_JIRA_ISSUE_TYPE' is not an issue type of $CFG_TRACKER_PROJECT (${types:-none listed}) — create (the morning report's issue, split children) would fail"; fi
    else
      warn "jira.issue_type '$CFG_JIRA_ISSUE_TYPE' not checked — the project's issue types are not readable: ${TRK_ERR:-no answer}"
    fi
  fi
}

# _doctor_status: the status.* keys (docs/autopilot.md#task-status) — through the adapter's status-check (one listing
# or query): per state the name it resolves to and what it was checked against, off, or a WARN (labels only);
# status.todo set and not a list → a WARN (create fails then), not a label or an option → a WARN (created without
# it), ignored on Jira; unreadable → a WARN. GitHub: github.project empty → an INFO line; the project or its field
# not readable → an ERROR naming the token's permission
_doctor_status() {
  local k st v w
  if [ "$CFG_TRACKER" = github ] && [ -z "$CFG_GITHUB_PROJECT" ]; then
    info "status.* not used on github — set github.project to move the Status field of a project"; return 0
  fi
  [ -n "${REGENT_TRACKER_TOKEN:-}" ] || return 0
  [ "$CFG_TRACKER" != gitlab ] || [ -n "$CFG_TRACKER_HOST" ] || return 0
  [ "$CFG_TRACKER" != trello ] || [ -n "${REGENT_TRELLO_KEY:-}" ] || return 0
  [ "$CFG_TRACKER:$CFG_JIRA_API" != jira:cloud ] || [ -n "${REGENT_JIRA_EMAIL:-}" ] || return 0
  if ! _trk status-check; then
    case "$CFG_TRACKER:$TRK_ERR" in
      github:*"no single-select field"*) err "status.*: ${TRK_ERR#ERROR 200 } — set github.status_field to the field's name" ;;
      github:*) err "status.*: project $CFG_GITHUB_PROJECT not readable: ${TRK_ERR:-no answer} — the token needs the project scope (classic token) or Projects: read and write on the project's owner (fine-grained token)" ;;
      *) warn "status.* not checked — the tracker's lists, statuses or labels are not readable: ${TRK_ERR:-no answer}" ;;
    esac
    return 0
  fi
  while IFS="$(printf '\t')" read -r k st v w; do
    case "$k:$st" in
      :*) ;;
      todo:ignored) ok "status.todo: ignored on $(tracker_name) — a new issue starts in its workflow's initial status" ;;
      todo:none) case "$CFG_TRACKER" in
                   gitlab) warn "status.todo: none of '$v' is $w — new issues are created without a status label" ;;
                   github) warn "status.todo: none of '$v' is $w — new issues are created outside the project" ;;
                   *) warn "status.todo: none of '$v' is $w — create (the morning report's card, split children) would fail" ;;
                 esac ;;
      *:ok) ok "status.$k: $v ($w)" ;;
      *:off) ok "status.$k: off" ;;
      *:none) warn "status.$k: none of '$v' is $w — labels only" ;;
    esac
  done <<EOF
$TRK_OUT
EOF
}

# _doctor_type: what feeds the change type and the priority on this tracker (labels, and the native values of the
# list's native column — docs/autopilot.md#per-issue), then the effective type.<type> values in AP_TYPE_ORDER and
# priority. No call
_doctor_type() {
  local t n v s=""
  case "$CFG_TRACKER" in
    jira) ok "type/priority: labels + Jira issue type and priority (their names)" ;;
    github) ok "type/priority: labels + GitHub issue type (an organization's issue types)" ;;
    gitlab) ok "type/priority: labels + GitLab issue_type (issue, incident, task, test_case …)" ;;
    *) ok "type/priority: labels only ($(tracker_name) has no native type or priority)" ;;
  esac
  for t in $(printf '%s' "${AP_TYPE_ORDER:-bugfix,feature,refactor}" | tr ',' ' '); do
    n=CFG_TYPE_$(printf '%s' "$t" | tr 'a-z' 'A-Z'); v=${!n:-}
    s="$s · $t = ${v:-(none)}"
  done
  ok "type: ${s# · } — the first match in this order wins, none → feature"
  ok "priority: ${CFG_PRIORITY:-(none)} — highest first, none → last"
}

# _doctor_routing: the model routing keys that are set (docs/autopilot.md#model-routing) — none: routing off
_doctor_routing() {
  local k n v set=""
  for k in model.S model.M model.L model.propose model.apply model.verify model.rework model.archive \
           effort.S effort.M effort.L effort.propose effort.apply effort.verify effort.rework effort.archive; do
    n=CFG_$(printf '%s' "$k" | tr 'a-z.-' 'A-Z__'); v=${!n:-}
    [ -z "$v" ] || set="$set, $k = $v"
  done
  if [ -z "$set" ]; then ok "model routing: off"
  else ok "model routing: ${set#, } — a route needs its A/B first (docs/evals.md#model-routing-ab)"; fi
}

# _doctor_archive: archive = in-mr — an OK line (the archive is a commit of the MR itself, on any tracker); archive = mr
# on a tracker without merge requests (Trello, Jira) — a WARN: no merged MR is ever found, nothing is archived
_doctor_archive() {
  case "$CFG_ARCHIVE" in
    in-mr) ok "archive: in-mr — /regent:archive on the change branch before the MR" ;;
    mr) tracker_mrs || warn "archive = mr needs merge requests (github|gitlab) — nothing is archived" ;;
  esac
}

# _doctor_notify: notify.command (or REGENT_NOTIFY_COMMAND of the env file, which wins) — only its first word is named, a
# WARN when that is not on PATH or not executable; the rest of the command (it may carry a topic or a secret) is never
# printed, and the command is never run (docs/autopilot.md#notifications)
_doctor_notify() {
  local cmd first src
  cmd=$(notify_command); src=$(notify_source)
  cmd=${cmd#"${cmd%%[![:space:]]*}"}
  if [ -z "$cmd" ]; then ok "notify: off (notify.command empty)"; return 0; fi
  first=${cmd%%[[:space:]]*}
  case "$first" in *=*) warn "notify: the command starts with a variable assignment — start it with a script, which reads the environment itself (from $src)"; return 0 ;; esac
  case "$first" in "~") first=$HOME ;; "~/"*) first="$HOME/${first#\~/}" ;; esac
  if command -v "$first" >/dev/null 2>&1 || [ -x "$first" ]; then ok "notify: $first on every new park (from $src)"
  else warn "notify: $first not found (from $src) — a new park would not be announced; install it, fix the path or leave notify.command empty"; fi
}

# _doctor_tools: archive on and allowed_tools without Bash(mkdir:*) (or a bare Bash) — the archive session runs
# `mkdir -p <SDD>/changes/archive` and would be denied; a WARN naming the key
_doctor_tools() {
  [ "$CFG_ARCHIVE" != off ] || return 0
  case "$(printf "%s" ",$CFG_ALLOWED_TOOLS," | sed 's/ *, */,/g')" in
    *",Bash(mkdir:*),"*|*",Bash,"*|*",Bash(*),"*) return 0 ;;
  esac
  warn "archive = $CFG_ARCHIVE but allowed_tools has no Bash(mkdir:*) — the archive session creates $SD/changes/archive with mkdir and would be denied; add Bash(mkdir:*) to allowed_tools in $CONFIG_FILE"
}

# _doctor_weekly_expire: limits.weekly_expire on — the effective setting; WARN for a weekly_expire_stop that raises
# nothing or is 100, and when schedule.window (and its days) never overlaps the last weekly_expire_minutes before the
# weekly reset (the snapshot's, moved on by whole weeks when it has passed)
_doctor_weekly_expire() {
  local m=$CFG_LIMITS_WEEKLY_EXPIRE_MINUTES st=$CFG_LIMITS_WEEKLY_EXPIRE_STOP now r b
  [ "$CFG_LIMITS_WEEKLY_EXPIRE" != off ] || return 0
  if [ "$CFG_LIMITS_WEEKLY_EXPIRE" = fit ]; then
    ok "limits.weekly_expire: fit — the last $m min before the weekly reset price a step at its estimate × 1.0"
  else
    ok "limits.weekly_expire: step — the last $m min before the weekly reset, a tick in the window stops at $st% instead of $CFG_LIMITS_WEEKLY_STOP%"
    if [ "$st" -le "$CFG_LIMITS_WEEKLY_STOP" ]; then
      warn "limits.weekly_expire_stop = $st is not above limits.weekly_stop = $CFG_LIMITS_WEEKLY_STOP — step does no more than fit"
    elif [ "$st" -eq 100 ]; then
      warn "limits.weekly_expire_stop = 100 can block every session of the account until the weekly reset, yours included — 99 or lower keeps a margin"
    fi
  fi
  _snap_read || true
  r=$SNAP_SD_RESET; now=$(ap_now)
  if [ -z "$r" ]; then info "limits.weekly_expire: the weekly reset is unknown (no snapshot) — not checked against schedule.window"; return 0; fi
  [ "$r" -gt "$now" ] || r=$(( r + ((now - r) / SEVEN_DAYS + 1) * SEVEN_DAYS ))
  # the first window that ends after the expiring window opened: it overlaps when it starts before the reset
  if b=$(window_bounds $(( r - m * 60 ))) && [ "${b% *}" -lt "$r" ]; then return 0; fi
  # outside the window with reduced work fit still prices the steps; only step needs the window
  [ "$CFG_LIMITS_WEEKLY_EXPIRE:$CFG_SCHEDULE_OUTSIDE" != fit:reduced ] || return 0
  warn "limits.weekly_expire = $CFG_LIMITS_WEEKLY_EXPIRE but schedule.window $CFG_SCHEDULE_WINDOW ($CFG_SCHEDULE_DAYS) never overlaps the last $m min before the weekly reset ($(fmt_time "$r")) — $( [ "$CFG_SCHEDULE_OUTSIDE" = off ] && echo "it never opens" || echo "no step passes limits.weekly_stop")"
}

# _doctor_schedule: an installed schedule job (a launchd plist or systemd unit of this project, or of `schedule install
# --all`) runs the autopilot.sh path written when it was installed — a plugin update moves the plugin, so a job that
# runs another path than this script is a WARN (schedule install again). The loop and a crontab line leave no file
_doctor_schedule() {
  local f p
  _sched_vars 15
  for f in "$SCH_PLIST" "$SCH_UNIT_DIR/$SCH_UNIT.service" "$HOME/Library/LaunchAgents/com.regent.autopilot.all.plist" \
           "$SCH_UNIT_DIR/regent-autopilot-all.service"; do
    [ -f "$f" ] || continue
    case "$f" in
      *.plist) p=$(sed -n 's#^[[:space:]]*<string>\(.*autopilot\.sh\)</string>[[:space:]]*$#\1#p' "$f" | head -n 1 | sed -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g') ;;
      *) p=$(sed -n 's/^ExecStart=.*"\([^"]*autopilot\.sh\)".*$/\1/p' "$f" | head -n 1 | sed -e 's/\\"/"/g' -e 's/\\\\/\\/g' -e 's/%%/%/g' -e 's/\$\$/$/g') ;;
    esac
    [ -n "$p" ] || continue
    if [ "$p" = "$SCH_SCRIPT" ]; then ok "schedule job $f runs this plugin"
    else warn "schedule job $f runs $p, not this plugin ($SCH_SCRIPT) — run 'autopilot.sh schedule install' again"; fi
  done
}

# _doctor_smoke: the project's `make smoke` (/regent:verify Stage 8, the contract in skills/init/SKILL.md) — none: INFO; with
# a `smoke-ready` target the requirements are checked by running it (it starts nothing), without the runner's secrets
_doctor_smoke() {
  local f mk="" l mac=""
  _has_target() { grep -Eq "^([^#:=[:space:]][^#:=]*[ 	])?$1([ 	][^:=]*)?:([^=]|$)" "$mk"; }
  for f in GNUmakefile makefile Makefile; do [ -f "$f" ] && { mk=$f; break; }; done
  if [ -z "$mk" ] || ! _has_target smoke; then
    info "smoke: no \`make smoke\` — Stage 8 of /regent:verify walks the main path by hand, or the MR says \"Smoke: not run\" (docs/autopilot.md#smoke-check)"
  elif ! command -v make >/dev/null 2>&1; then warn "smoke: $mk has a smoke target, but make is not on PATH"
  elif ! _has_target smoke-ready; then ok "smoke: make smoke (no smoke-ready target — its requirements are not checked)"
  elif l=$(_noenv make -s smoke-ready 2>&1 < /dev/null); then
    # doctor runs outside the sessions' sandbox, which on macOS refuses a listening port by default
    [ "$(uname -s)" != Darwin ] || mac="; a session may listen on a port only with sandbox.network.allowLocalBinding (docs/autopilot.md#smoke-check)"
    ok "smoke: make smoke, its requirements are met on this host$mac"
  else
    l=$(printf '%s\n' "$l" | grep -v '^make[:[]' | awk 'NF { s = $0 } END { print s }')
    warn "smoke: make smoke cannot run on this host — ${l:-make smoke-ready failed}; the MRs will say \"Smoke: not run\""
  fi
}

cmd_doctor() {
  local errors=0 warnings=0 t r cfg_ok=1 pf
  ok()   { echo "OK $*"; }
  err()  { echo "ERROR $*"; errors=$((errors + 1)); }
  warn() { echo "WARN  $*"; warnings=$((warnings + 1)); }
  info() { echo "INFO  $*"; }

  if out=$(config_load); then
    config_load >/dev/null
    ok "$CONFIG_FILE valid (enabled=$CFG_ENABLED, autonomy=$CFG_AUTONOMY, tracker=$CFG_TRACKER)"
  else
    cfg_ok=0
    while IFS= read -r line; do err "${line#ERROR }"; done <<EOF
$out
EOF
  fi
  for t in jq curl git claude; do
    if command -v "$t" >/dev/null 2>&1; then ok "$t on PATH"; else err "$t not on PATH"; fi
  done
  command -v claude >/dev/null 2>&1 && _doctor_claude
  if t=$(_sha256_tool); then ok "sha256: $t"
  else warn "no sha256 tool (sha256sum, shasum, openssl) — MRs get no audit checksum"; fi
  if [ -d "$SD/docs" ]; then ok "SDD project ($SD/docs/)"; else err "not an SDD project: no $SD/docs/ here (run /regent:init)"; fi
  _doctor_paths

  pf=$(project_env_file)
  if [ -f "$AUTOPILOT_ENV_FILE" ]; then _doctor_mode "env file" "$AUTOPILOT_ENV_FILE"
  else warn "no env file $AUTOPILOT_ENV_FILE — the tokens must come from the environment"; fi
  [ ! -f "$pf" ] || _doctor_project_env "$pf"
  config_load_env
  if limits_budgets_check > /dev/null; then
    [ -z "${REGENT_BUDGET_FIVE_HOUR_USD:-}${REGENT_BUDGET_WEEKLY_USD:-}" ] \
      || ok "global budgets (every project): five hours \$${REGENT_BUDGET_FIVE_HOUR_USD:-per project}, weekly \$${REGENT_BUDGET_WEEKLY_USD:-per project}"
  else
    while IFS= read -r line; do err "${line#ERROR }"; done <<EOF
$(limits_budgets_check)
EOF
  fi

  if [ "$cfg_ok" = 1 ]; then
    if [ -n "$CFG_TRACKER_PROJECT" ]; then ok "tracker $CFG_TRACKER project $CFG_TRACKER_PROJECT"
    else err "tracker.project is empty"; fi
    case "$CFG_TRACKER" in gitlab|jira) [ -n "$CFG_TRACKER_HOST" ] || err "tracker.host is empty ($CFG_TRACKER needs the host)" ;; esac
    case "$CFG_TRACKER" in
      github|gitlab|jira)
        if [ -n "$CFG_ALLOWED_AUTHORS" ]; then ok "allowed_authors: $CFG_ALLOWED_AUTHORS"
        else err "allowed_authors is empty — on $CFG_TRACKER anyone who can label an issue would feed the model"; fi ;;
    esac
    for t in REGENT_TRACKER_TOKEN $([ "$CFG_TRACKER" = trello ] && echo REGENT_TRELLO_KEY) \
             $([ "$CFG_TRACKER:$CFG_JIRA_API" = jira:cloud ] && echo REGENT_JIRA_EMAIL); do
      if [ -n "${!t:-}" ]; then ok "$t set (from $(_env_origin "$t"))"; else err "$t not set (env file or environment)"; fi
    done
    _doctor_files
    _doctor_server
    [ "$CFG_TRACKER" != jira ] || _doctor_jira
    _doctor_status
    _doctor_type
    _doctor_isolation
    _doctor_git
    _doctor_routing
    _doctor_archive
    _doctor_notify
    _doctor_tools
    _doctor_smoke
    _doctor_weekly_expire
    _doctor_schedule
  fi

  r=OK; [ "$warnings" -gt 0 ] && r=WARN; [ "$errors" -gt 0 ] && r=ERROR
  echo "RESULT: $r (errors=$errors warnings=$warnings)"
  [ "$errors" -eq 0 ]
}

# sourced (the tests call the functions): no command
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

[ $# -ge 1 ] || usage
case "$1" in
  step)   shift; cmd_step "$@" ;;
  triage) shift; cmd_triage "$@" ;;
  doctor) [ $# -eq 1 ] || usage; cmd_doctor ;;
  tick)   case "$#:${2:-}" in 1:|2:--shadow|2:--all-prepare|2:--all-run) cmd_tick ${2:+"$2"} ;; 2:--all) cmd_tick_all ;; *) usage ;; esac ;;
  select) shift; cmd_select "$@" ;;
  report) shift; case " $* " in *" --all "*) cmd_report_all "$@" ;; *) cmd_report "$@" ;; esac ;;
  insights) shift; cmd_insights "$@" ;;
  audit)  shift; cmd_audit "$@" ;;
  shadow-report) shift; cmd_shadow_report "$@" ;;
  shadow-reset)  [ $# -eq 1 ] || usage; shadow_reset ;;
  estimates)     [ $# -eq 1 ] || usage; config_load || exit 2; estimates_report ;;
  status) case "$#:${2:-}" in 1:|2:--tracker) cmd_status ${2:+"$2"} ;; 2:--all) cmd_status_all ;; *) usage ;; esac ;;
  limits) [ $# -eq 1 ] || usage; cmd_limits ;;
  schedule) shift; cmd_schedule "$@" ;;
  stop)   [ $# -eq 1 ] || usage; cmd_stop ;;
  resume) [ $# -eq 1 ] || usage; cmd_resume ;;
  *) usage ;;
esac
