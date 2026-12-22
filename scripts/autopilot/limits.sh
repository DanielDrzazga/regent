#!/usr/bin/env bash
# limits.sh — the autopilot limits: how many USD the next step may cost (docs/autopilot.md#limits).
#
# Sourced by scripts/autopilot.sh after config.sh and config_load (not run on its own); `autopilot.sh limits`
# prints its three layers. Requires jq and awk; USD arithmetic in awk (LC_ALL=C: a decimal dot in any locale),
# two decimals.
#
# Layers, in order:
#   a. reactive  — $AP_HOME/limit-until holds an epoch in the future (a step hit a limit) → 0, reason limit-hit
#   b. snapshot  — the rate limits in ~/.cache/regent/limits.json (written by scripts/statusline.sh, by
#                  limits_snapshot_from_stream and the probe): a window counts when the file was written within
#                  limits.snapshot_max_age and the window's resets_at is in the future. five_hour used ≥ the stop
#                  of the phase (limits.five_hour_stop in the window, limits.five_hour_stop_outside outside) → 0,
#                  reason five-hour (skipped once per reset by limits.expire = step, below); seven_day used ≥
#                  limits.weekly_stop (limits.weekly_expire_stop in the expiring weekly window, limits.weekly_expire =
#                  step) → 0, reason weekly
#   c. ledger    — $AP_HOME/ledger.tsv, autopilot's own spend of every project: remaining = min(budget.five_hour_usd
#                  − the last 5 h, budget.weekly_usd − the last 7 days), never below 0 (reason budget-5h / budget-week
#                  at 0); REGENT_BUDGET_FIVE_HOUR_USD / REGENT_BUDGET_WEEKLY_USD (env file) replace the two keys when set
#
# Functions:
#   limits_check                       sets LIMITS_REMAINING (USD, two decimals), LIMITS_REASON (ok | limit-hit |
#                                      five-hour | weekly | budget-5h | budget-week), LIMITS_UNTIL (the epoch
#                                      the block ends, empty when unknown), LIMITS_FIT (the fit factor of an estimate:
#                                      1.3, or 1.0 in an expiring window), LIMITS_EXPIRE (empty · fit · step: the
#                                      expiring window, step = its five-hour block skipped by the step allowance) and
#                                      LIMITS_WEEKLY (empty · fit · step: the expiring weekly window, step = the weekly
#                                      use is at limits.weekly_stop or above and below limits.weekly_expire_stop)
#   limits_expiring                    0 when the five-hour window is about to expire (docs/autopilot.md#the-expiring-
#                                      window): limits.expire not off; the snapshot written within min(limits.
#                                      snapshot_max_age, 300) s; five_hour.resets_at in the future and at most
#                                      limits.expire_minutes away; no limit-until; seven_day known and below
#                                      its stop (WEEKLY_STOP). No fresh snapshot → 1 (fail closed). EXPIRE_RESET: the reset
#   limits_weekly_expiring             0 when the weekly window is about to expire (docs/autopilot.md#the-expiring-weekly-
#                                      window): limits.weekly_expire not off; the snapshot as young as above;
#                                      seven_day.resets_at in the future and at most limits.weekly_expire_minutes away; no
#                                      limit-until; seven_day known. No fresh snapshot → 1 (fail closed). Always sets
#                                      WEEKLY_STOP, the weekly stop in force: limits.weekly_stop, or limits.
#                                      weekly_expire_stop when that is higher, the window is open, limits.weekly_expire =
#                                      step, in the window phase, in a tick (REGENT_AUTOPILOT_EXPIRE=1)
#   limits_expire_open                 0 when the step allowance of this reset is open: the marker expire.used
#                                      (`<five_hour.resets_at> TAB <tick id>`) is absent, names another reset, or names
#                                      this tick (REGENT_AUTOPILOT_TICK) — after limits_expiring
#   limits_expire_take <tick id>       writes the marker for EXPIRE_RESET (tmp + mv): the allowance of this reset is
#                                      used. In shadow mode the marker is <shadow dir>/expire.used (shadow_start); the
#                                      real one is refused there (ap_write)
#   limits_remaining_usd               prints LIMITS_REMAINING of limits_check: one number, 0.00 = no step
#   limits_record <key> <step> <cost_usd> <session_id>
#                                      appends `epoch TAB project TAB key TAB step TAB cost_usd TAB session_id TAB
#                                      tick` — tick: REGENT_AUTOPILOT_TICK (`<epoch>-<pid>`, exported by `tick`), else `-`.
#                                      Every reader uses columns 1–6: a line of 6 columns (an older ledger) stays valid
#   limits_hit [five_hour|seven_day]   writes limit-until — five_hour (default): the snapshot's five_hour.resets_at when
#                                      it is in the future, else now + 1800; seven_day: its seven_day.resets_at, else
#                                      now + 21600 (a weekly limit does not clear in 30 minutes)
#   limits_hit_window <stream-json> [<log>]
#                                      the window a session or probe hit: the rateLimitType of the last rejected
#                                      rate_limit_event (status neither allowed nor allowed_warning; seven_day* →
#                                      seven_day), else a rejected unifiedWindows entry, else `weekly limit` in the log
#                                      or the result text → seven_day, else five_hour
#   limits_snapshot_from_stream <file> the last `rate_limit_event` of a stream-json file → limits.json
#                                      (utilization × 100 → used_percentage, resetsAt → resets_at); no event → as is
#   limits_snapshot_fresh              0 when limits.json was written within limits.snapshot_max_age, has a window
#                                      and no window's resets_at has passed
#   limits_probe                       when the snapshot is not fresh and no limit-until blocks: one haiku turn in
#                                      stream-json to refresh the snapshot, its cost recorded as step `probe`;
#                                      a failed probe is not an error (the ledger decides). With limits.expire not
#                                      off, also a snapshot fresh by limits.snapshot_max_age but older than 300 s whose
#                                      five_hour.resets_at is within limits.expire_minutes (the expiring window's age);
#                                      the same for limits.weekly_expire and seven_day.resets_at. A last rate_limit_event
#                                      whose status is a rejection → limits_hit <its window> and
#                                      `INFO probe: rate limit <status> (<type>) — no step until <time>`
#   limits_prune                       once a day (the marker ledger.pruned holds the day; never in shadow mode):
#                                      under the mkdir lock ledger.prune.lock (held → skipped; older than 1 h → a
#                                      prune that died, taken over) ledger.tsv is renamed to ledger.tsv.pruning, then
#                                      after 1 s (an appender that opened the old file finishes) the lines younger
#                                      than the keep days are appended to ledger.tsv as they are, the older ones
#                                      collapsed into one line per project and key (`<newest epoch> project key
#                                      pruned <sum> - -`), and .pruning is removed. The appends use >>, one write per
#                                      line, so a line appended after the rename is never lost; a line already in
#                                      ledger.tsv (a prune that died after its append) is not appended twice. Nothing
#                                      older than the keep days → no rewrite. Per project and key the sums stay equal
#   _ledger_read                       the ledger's lines: ledger.tsv.pruning (while a prune runs) and ledger.tsv —
#                                      every reader of the real ledger goes through it (_ledger_sums, step.sh
#                                      _task_spent, report.sh _spend_lines, tick_end); a line in both for a moment
#                                      counts twice: fail closed
#   limits_report                      the `autopilot.sh limits` text, ending with the expire line: `expire: <off|fit|
#                                      step> — the five-hour window resets in <n> min[ (expiring: …)][, the extra step
#                                      used for this reset]`; with limits.weekly_expire not off also `weekly expire: …`
#   limits_budgets_check               1 (ERROR lines) when REGENT_BUDGET_FIVE_HOUR_USD or _WEEKLY_USD is set but not
#                                      an amount; an invalid one counts as 0 meanwhile (fail closed)
# Environment: REGENT_LIMITS_FILE — the snapshot (default ~/.cache/regent/limits.json);
#   REGENT_AUTOPILOT_HOME — ledger.tsv, limit-until (default ~/.cache/regent/autopilot);
#   REGENT_AUTOPILOT_PROBE_TIMEOUT — seconds before the probe is killed (default 120);
#   REGENT_AUTOPILOT_LEDGER_KEEP_DAYS — days of ledger lines limits_prune keeps as they are (default 35; below 8
#   counts as 8, so the 7-day window never sees a collapsed line);
#   REGENT_AUTOPILOT_TICK — the tick id of the ledger's 7th column (set by `tick`);
#   AUTOPILOT_PHASE — window | outside, picks the five-hour stop (default window); the step allowance and
#   limits.weekly_expire_stop need window;
#   REGENT_AUTOPILOT_EXPIRE — 1: the step allowance may skip the five-hour block, and limits.weekly_expire_stop may
#   replace limits.weekly_stop (exported by `tick` only: `step` and `triage <key>` by hand never pass a stop; `status`
#   and the board set it to show what a tick would do).
#
# The expiring window (limits.expire, docs/autopilot.md#the-expiring-window): in the last limits.expire_minutes before
# five_hour.resets_at, `fit` prices an estimate × 1.0 instead of × 1.3; `step` also lets one step per reset past the
# snapshot's five-hour stop — in the window phase, in a tick (REGENT_AUTOPILOT_EXPIRE=1), while five_hour used < 100,
# while the marker allows it. LIMITS_REMAINING stays the ledger's min(5 h, weekly); the weekly block and the ledger
# always apply, so no mode passes budget.five_hour_usd, budget.weekly_usd (or REGENT_BUDGET_*), and the session cap
# (step.sh _session_budget) still holds budget.per_task_usd and budget.per_step_usd.
#
# The expiring weekly window (limits.weekly_expire, docs/autopilot.md#the-expiring-weekly-window): the same for the last
# limits.weekly_expire_minutes before seven_day.resets_at — `fit` the factor 1.0, `step` also limits.weekly_expire_stop
# in place of limits.weekly_stop, for as many steps as fit below it (no marker). The five-hour block, the ledger and the
# session cap stay.

AP_HOME=${AP_HOME:-${REGENT_AUTOPILOT_HOME:-${HOME:-/tmp}/.cache/regent/autopilot}}
LIMITS_FILE=${REGENT_LIMITS_FILE:-${HOME:-/tmp}/.cache/regent/limits.json}
LEDGER_FILE="$AP_HOME/ledger.tsv"
LIMIT_UNTIL_FILE="$AP_HOME/limit-until"
# the step allowance's marker: one per machine (the five-hour window is the account's, as the snapshot); shadow_start
# moves it into the shadow dir
EXPIRE_FILE="$AP_HOME/expire.used"
# the expiring window trusts a snapshot no older than this (s), or limits.snapshot_max_age when that is lower
EXPIRE_MAX_AGE=300
FIVE_HOURS=18000
SEVEN_DAYS=604800

# _snap_read: SNAP_WRITTEN SNAP_FH_USED SNAP_FH_RESET SNAP_SD_USED SNAP_SD_RESET (empty when absent); 1 = no file
_snap_read() {
  local line
  SNAP_WRITTEN=""; SNAP_FH_USED=""; SNAP_FH_RESET=""; SNAP_SD_USED=""; SNAP_SD_RESET=""
  [ -f "$LIMITS_FILE" ] || return 1
  line=$(jq -r '[.written, .five_hour.used_percentage, .five_hour.resets_at,
                 .seven_day.used_percentage, .seven_day.resets_at]
                | map(if type == "number" then tostring else "-" end) | join(" ")' "$LIMITS_FILE" 2>/dev/null) || return 1
  [ -n "$line" ] || return 1
  set -- $line
  [ "$1" = - ] && return 1
  SNAP_WRITTEN=${1%.*}
  [ "$2" = - ] || SNAP_FH_USED=$2
  [ "$3" = - ] || SNAP_FH_RESET=${3%.*}
  [ "$4" = - ] || SNAP_SD_USED=$4
  [ "$5" = - ] || SNAP_SD_RESET=${5%.*}
  return 0
}

# _snap_young: the snapshot (already read) was written within limits.snapshot_max_age
_snap_young() {
  [ -n "$SNAP_WRITTEN" ] && [ $(( $(ap_now) - SNAP_WRITTEN )) -le "$CFG_LIMITS_SNAPSHOT_MAX_AGE" ]
}

# _ge <a> <b>: a ≥ b as numbers (decimals allowed)
_ge() { LC_ALL=C awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }

_limit_until() {
  local u
  [ -f "$LIMIT_UNTIL_FILE" ] || return 1
  read -r u < "$LIMIT_UNTIL_FILE" 2>/dev/null || return 1
  case "$u" in ''|*[!0-9]*) return 1 ;; esac
  echo "$u"
}

limits_snapshot_fresh() {
  local now
  _snap_read || return 1
  _snap_young || return 1
  [ -n "$SNAP_FH_USED$SNAP_SD_USED" ] || return 1
  now=$(ap_now)
  [ -z "$SNAP_FH_RESET" ] || [ "$SNAP_FH_RESET" -gt "$now" ] || return 1
  [ -z "$SNAP_SD_RESET" ] || [ "$SNAP_SD_RESET" -gt "$now" ] || return 1
  return 0
}

# _budgets: B5 B7 (USD) and B5_SRC B7_SRC (their names) — REGENT_BUDGET_FIVE_HOUR_USD / REGENT_BUDGET_WEEKLY_USD from
# the env file (one budget for every project of this machine) when set, else budget.five_hour_usd /
# budget.weekly_usd; a value that is not an amount counts as 0 (no step — limits_budgets_check says why)
_budgets() {
  B5=$CFG_BUDGET_FIVE_HOUR_USD; B5_SRC=budget.five_hour_usd
  B7=$CFG_BUDGET_WEEKLY_USD; B7_SRC=budget.weekly_usd
  if [ -n "${REGENT_BUDGET_FIVE_HOUR_USD:-}" ]; then B5=$REGENT_BUDGET_FIVE_HOUR_USD; B5_SRC=REGENT_BUDGET_FIVE_HOUR_USD; fi
  if [ -n "${REGENT_BUDGET_WEEKLY_USD:-}" ]; then B7=$REGENT_BUDGET_WEEKLY_USD; B7_SRC=REGENT_BUDGET_WEEKLY_USD; fi
  case "$B5" in ''|*[!0-9.]*|*.*.*|.*|*.) B5=0 ;; esac
  case "$B7" in ''|*[!0-9.]*|*.*.*|.*|*.) B7=0 ;; esac
}

# limits_budgets_check: 1 with an ERROR line per global budget of the env file that is not an amount in USD
limits_budgets_check() {
  local v rc=0
  for v in REGENT_BUDGET_FIVE_HOUR_USD REGENT_BUDGET_WEEKLY_USD; do
    [ -n "${!v:-}" ] || continue
    case "${!v}" in *[!0-9.]*|*.*.*|.*|*.) echo "ERROR $v '${!v}' is not an amount in USD (env file)"; rc=1 ;; esac
  done
  return "$rc"
}

# _ledger_sums: "<spent 5 h> <spent 7 days> <remaining> <reason> <until>" from the ledger and the budgets.
# until: the epoch at which enough spend leaves the exhausted window for the budget to be above 0 again.
_ledger_sums() {
  _budgets
  _ledger_read | sort -n -k1,1 | LC_ALL=C awk -F '\t' -v now="$(ap_now)" -v b5="$B5" -v b7="$B7" \
      -v h5="$FIVE_HOURS" -v d7="$SEVEN_DAYS" '
    $1 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+(\.[0-9]+)?$/ {
      age = now - $1
      if (age < 0 || age >= d7) next
      n7++; e7[n7] = $1; c7[n7] = $5; s7 += $5
      if (age < h5) { n5++; e5[n5] = $1; c5[n5] = $5; s5 += $5 }
    }
    function free_at(n, e, c, s, b, span,    i) {
      for (i = 1; i <= n; i++) { s -= c[i]; if (b - s >= 0.005) return e[i] + span }
      return ""
    }
    END {
      r5 = b5 - s5; r7 = b7 - s7; rem = (r5 < r7) ? r5 : r7
      if (rem < 0.005) rem = 0
      reason = "ok"; until = ""
      if (r7 < 0.005) { reason = "budget-week"; until = free_at(n7, e7, c7, s7, b7, d7) }
      else if (r5 < 0.005) { reason = "budget-5h"; until = free_at(n5, e5, c5, s5, b5, h5) }
      printf "%.2f %.2f %.2f %s %s\n", s5, s7, rem, reason, (until == "" ? "-" : until)
    }'
}

# --- the expiring window (limits.expire) ----------------------------------------------------------------------
# _expire_age: the snapshot age the expiring window trusts — min(limits.snapshot_max_age, EXPIRE_MAX_AGE) s
_expire_age() {
  if [ "$CFG_LIMITS_SNAPSHOT_MAX_AGE" -lt "$EXPIRE_MAX_AGE" ]; then echo "$CFG_LIMITS_SNAPSHOT_MAX_AGE"; else echo "$EXPIRE_MAX_AGE"; fi
}

# _expire_near: the snapshot (already read) has a five_hour.resets_at in the future, at most limits.expire_minutes away
_expire_near() {
  local now
  now=$(ap_now)
  [ -n "$SNAP_FH_RESET" ] && [ "$SNAP_FH_RESET" -gt "$now" ] \
    && [ $(( SNAP_FH_RESET - now )) -le $(( CFG_LIMITS_EXPIRE_MINUTES * 60 )) ]
}

# _weekly_expire_near: the snapshot (already read) has a seven_day.resets_at in the future, at most
# limits.weekly_expire_minutes away
_weekly_expire_near() {
  local now
  now=$(ap_now)
  [ -n "$SNAP_SD_RESET" ] && [ "$SNAP_SD_RESET" -gt "$now" ] \
    && [ $(( SNAP_SD_RESET - now )) -le $(( CFG_LIMITS_WEEKLY_EXPIRE_MINUTES * 60 )) ]
}

limits_weekly_expiring() {
  local now u
  WEEKLY_STOP=$CFG_LIMITS_WEEKLY_STOP
  [ "${CFG_LIMITS_WEEKLY_EXPIRE:-off}" != off ] || return 1
  now=$(ap_now)
  if u=$(_limit_until) && [ "$u" -gt "$now" ]; then return 1; fi
  _snap_read || return 1
  [ $(( now - SNAP_WRITTEN )) -le "$(_expire_age)" ] || return 1
  [ -n "$SNAP_SD_USED" ] && _weekly_expire_near || return 1
  if [ "$CFG_LIMITS_WEEKLY_EXPIRE" = step ] && [ "${AUTOPILOT_PHASE:-}" = window ] && [ "${REGENT_AUTOPILOT_EXPIRE:-}" = 1 ] \
      && [ "$CFG_LIMITS_WEEKLY_EXPIRE_STOP" -gt "$WEEKLY_STOP" ]; then
    WEEKLY_STOP=$CFG_LIMITS_WEEKLY_EXPIRE_STOP
  fi
  return 0
}

limits_expiring() {
  local now u
  EXPIRE_RESET=""
  [ "${CFG_LIMITS_EXPIRE:-off}" != off ] || return 1
  now=$(ap_now)
  if u=$(_limit_until) && [ "$u" -gt "$now" ]; then return 1; fi
  # without a fresh snapshot (shadow mode runs no probe; a probe can fail) the window is never expiring: fail closed
  _snap_read || return 1
  [ $(( now - SNAP_WRITTEN )) -le "$(_expire_age)" ] || return 1
  _expire_near || return 1
  # what the step spends counts in the weekly window in full — known and below its stop (the one in force: the weekly
  # window may be expiring too)
  [ -n "$SNAP_SD_USED" ] && [ -n "$SNAP_SD_RESET" ] && [ "$SNAP_SD_RESET" -gt "$now" ] || return 1
  limits_weekly_expiring || true
  _ge "$SNAP_SD_USED" "$WEEKLY_STOP" && return 1
  EXPIRE_RESET=$SNAP_FH_RESET
  return 0
}

limits_expire_open() {
  local r="" t=""
  [ -n "${EXPIRE_RESET:-}" ] || return 1
  [ -e "$EXPIRE_FILE" ] || return 0
  { IFS=$'\t' read -r r t < "$EXPIRE_FILE"; } 2>/dev/null
  # a marker that cannot be read names no reset: closed (fail closed; removing the file opens it)
  case "$r" in ''|*[!0-9]*) return 1 ;; esac
  [ "$r" != "$EXPIRE_RESET" ] && return 0
  [ -n "${REGENT_AUTOPILOT_TICK:-}" ] && [ "$t" = "$REGENT_AUTOPILOT_TICK" ]
}

limits_expire_take() {
  local tick=${1:-}
  [ -n "${EXPIRE_RESET:-}" ] || { echo "ERROR limits_expire_take: not in the expiring window" >&2; return 1; }
  case "$tick" in ''|*[!0-9-]*) echo "ERROR limits_expire_take <tick id>: '$tick'" >&2; return 1 ;; esac
  # the real marker passes the shadow guard; shadow_start moved EXPIRE_FILE into the shadow dir
  case "$EXPIRE_FILE" in "$AP_HOME/expire.used") ap_write "the marker $EXPIRE_FILE" || return 1 ;; esac
  mkdir -p "$(dirname "$EXPIRE_FILE")" || return 1
  printf '%s\t%s\n' "$EXPIRE_RESET" "$tick" > "$EXPIRE_FILE.tmp.$$" && mv "$EXPIRE_FILE.tmp.$$" "$EXPIRE_FILE"
}

# _expire_step_ok: the step allowance may skip the snapshot's five-hour block now (limits_expiring first) — step mode,
# the window phase, a tick (REGENT_AUTOPILOT_EXPIRE=1), five_hour used below 100 (not blocked yet), the marker open
_expire_step_ok() {
  [ "$CFG_LIMITS_EXPIRE" = step ] && [ "${AUTOPILOT_PHASE:-}" = window ] && [ "${REGENT_AUTOPILOT_EXPIRE:-}" = 1 ] \
    && [ -n "$SNAP_FH_USED" ] && ! _ge "$SNAP_FH_USED" 100 && limits_expire_open
}

limits_check() {
  local now u stop sums
  now=$(ap_now)
  LIMITS_UNTIL=""; LIMITS_FIT=1.3; LIMITS_EXPIRE=""; LIMITS_WEEKLY=""
  if u=$(_limit_until) && [ "$u" -gt "$now" ]; then
    LIMITS_REMAINING=0.00; LIMITS_REASON=limit-hit; LIMITS_UNTIL=$u; return 0
  fi
  if limits_expiring; then LIMITS_FIT=1.0; LIMITS_EXPIRE=fit; fi
  if limits_weekly_expiring; then LIMITS_FIT=1.0; LIMITS_WEEKLY=fit; fi
  if _snap_read && _snap_young; then
    stop=$CFG_LIMITS_FIVE_HOUR_STOP
    [ "${AUTOPILOT_PHASE:-window}" = window ] || stop=$CFG_LIMITS_FIVE_HOUR_STOP_OUTSIDE
    if [ -n "$SNAP_FH_USED" ] && [ -n "$SNAP_FH_RESET" ] && [ "$SNAP_FH_RESET" -gt "$now" ] && _ge "$SNAP_FH_USED" "$stop"; then
      # limits.expire = step: one step per reset past the five-hour stop; the weekly block and the ledger still apply
      if [ "$LIMITS_EXPIRE" = fit ] && _expire_step_ok; then
        LIMITS_EXPIRE=step
      else
        LIMITS_REMAINING=0.00; LIMITS_REASON=five-hour; LIMITS_UNTIL=$SNAP_FH_RESET; LIMITS_FIT=1.3; LIMITS_EXPIRE=""; LIMITS_WEEKLY=""; return 0
      fi
    fi
    if [ -n "$SNAP_SD_USED" ] && [ -n "$SNAP_SD_RESET" ] && [ "$SNAP_SD_RESET" -gt "$now" ] \
        && _ge "$SNAP_SD_USED" "$CFG_LIMITS_WEEKLY_STOP"; then
      # limits.weekly_expire = step: past limits.weekly_stop while below the stop of the expiring weekly window
      if [ -n "$LIMITS_WEEKLY" ] && ! _ge "$SNAP_SD_USED" "$WEEKLY_STOP"; then
        LIMITS_WEEKLY=step
      else
        LIMITS_REMAINING=0.00; LIMITS_REASON=weekly; LIMITS_UNTIL=$SNAP_SD_RESET; LIMITS_FIT=1.3; LIMITS_EXPIRE=""; LIMITS_WEEKLY=""; return 0
      fi
    fi
  fi
  sums=$(_ledger_sums)
  set -- $sums
  LIMITS_REMAINING=$3; LIMITS_REASON=$4
  [ "$5" = - ] || LIMITS_UNTIL=$5
  # nothing to spend: no expiring window to price (only the runner's free steps can be picked)
  if _ge 0 "$LIMITS_REMAINING"; then LIMITS_FIT=1.3; LIMITS_EXPIRE=""; LIMITS_WEEKLY=""; fi
  return 0
}

limits_remaining_usd() {
  limits_check
  echo "$LIMITS_REMAINING"
}

limits_record() {
  local cost project tick=${REGENT_AUTOPILOT_TICK:--}
  ap_write "the ledger $LEDGER_FILE" || return 1
  [ $# -eq 4 ] || { echo "ERROR limits_record <key> <step> <cost_usd> <session_id>" >&2; return 2; }
  cost=$(LC_ALL=C awk -v c="$3" 'BEGIN { if (c !~ /^[0-9]+(\.[0-9]+)?([eE]-?[0-9]+)?$/) c = 0; printf "%.6f", c }')
  project=$(basename "$(pwd)")
  case "$tick" in ''|*[!0-9-]*) tick=- ;; esac
  mkdir -p "$AP_HOME" || return 1
  # one short write with O_APPEND: lines of concurrent ticks never interleave
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(ap_now)" "$project" "$1" "$2" "$cost" "${4:--}" "$tick" >> "$LEDGER_FILE"
}

# _ledger_read: the real ledger's lines — ledger.tsv.pruning first while a prune runs, then ledger.tsv. A rename
# between the look and the read: what the read missed is in .pruning, read after it (a line read twice: fail closed)
_ledger_read() {
  local p="$LEDGER_FILE.pruning"
  if [ -f "$p" ]; then cat "$p" "$LEDGER_FILE" 2>/dev/null; return 0; fi
  cat "$LEDGER_FILE" 2>/dev/null
  if [ -f "$p" ]; then cat "$p" 2>/dev/null; fi
  return 0
}

# limits_prune: the daily rewrite of the ledger (the header above) — never in shadow mode (the shadow ledger stays)
limits_prune() {
  local today m keep cut p="$LEDGER_FILE.pruning" lock="$AP_HOME/ledger.prune.lock" mark="$AP_HOME/ledger.pruned"
  local tmp counts rec=1
  shadow_on && return 0
  today=$(ap_date "$(ap_now)" '%Y-%m-%d')
  m=""; { read -r m < "$mark"; } 2>/dev/null
  [ "$m" = "$today" ] && return 0
  keep=${REGENT_AUTOPILOT_LEDGER_KEEP_DAYS:-35}
  case "$keep" in ''|*[!0-9]*) keep=35 ;; esac
  keep=$((10#$keep)); [ "$keep" -lt 8 ] && keep=8
  mkdir -p "$AP_HOME" || return 0
  if ! mkdir "$lock" 2>/dev/null; then
    # a lock older than an hour: a prune that died — taken over (its .pruning is finished below)
    if [ -n "$(find "$lock" -maxdepth 0 -mmin +60 2>/dev/null)" ]; then
      rm -rf "$lock"; mkdir "$lock" 2>/dev/null || return 0
    else
      echo "INFO ledger prune skipped: $lock is held"; return 0
    fi
  fi
  # another tick may have pruned while this one waited for the lock
  m=""; { read -r m < "$mark"; } 2>/dev/null
  if [ "$m" = "$today" ]; then rmdir "$lock" 2>/dev/null; return 0; fi
  cut=$(( $(ap_now) - keep * 86400 ))
  if [ ! -f "$p" ]; then
    rec=0
    # nothing older than the keep days: nothing to rewrite
    if [ ! -f "$LEDGER_FILE" ] || ! LC_ALL=C awk -F '\t' -v c="$cut" \
        '$1 ~ /^[0-9]+$/ && $1 < c && $5 ~ /^[0-9]+(\.[0-9]+)?$/ { f = 1; exit } END { exit !f }' "$LEDGER_FILE"; then
      printf '%s\n' "$today" > "$mark.tmp.$$" && mv "$mark.tmp.$$" "$mark"
      rmdir "$lock" 2>/dev/null; return 0
    fi
    mv "$LEDGER_FILE" "$p" || { rmdir "$lock" 2>/dev/null; return 0; }
    # an appender that opened the old file before the rename finishes its one write
    sleep 1
  fi
  tmp="$AP_HOME/ledger.prune.$$"; counts="$tmp.n"
  # the kept lines as they are, the old ones collapsed per project and key; finishing a .pruning left by a prune that
  # died (rec=1), a line already in ledger.tsv (its append done) is left out, as often as it is there
  if ! LC_ALL=C awk -F '\t' -v c="$cut" -v cur="$LEDGER_FILE" -v rec="$rec" -v cf="$counts" '
      FILENAME == cur { if (rec) have[$0]++; next }
      $1 ~ /^[0-9]+$/ && $1 < c && $5 ~ /^[0-9]+(\.[0-9]+)?$/ {
        g = $2 SUBSEP $3; if (!(g in sum)) { ord[++n] = g; ep[g] = $1 }
        sum[g] += $5; if ($1 + 0 > ep[g] + 0) ep[g] = $1; old++; next }
      { kept[++k] = $0 }
      function emit(l) { if (have[l] > 0) { have[l]--; return } print l }
      END {
        for (i = 1; i <= k; i++) emit(kept[i])
        for (i = 1; i <= n; i++) {
          split(ord[i], a, SUBSEP)
          emit(sprintf("%s\t%s\t%s\tpruned\t%.6f\t-\t-", ep[ord[i]], a[1], a[2], sum[ord[i]]))
        }
        printf "%d %d\n", old, n > cf
      }' "$( [ -f "$LEDGER_FILE" ] && echo "$LEDGER_FILE" || echo /dev/null)" "$p" > "$tmp"; then
    rm -f "$tmp" "$counts"; rmdir "$lock" 2>/dev/null
    echo "WARN  ledger prune failed — $p stays and is read with the ledger"; return 0
  fi
  # one write per line (O_APPEND): a concurrent appender's line never lands inside one of these
  while IFS= read -r m; do printf '%s\n' "$m"; done < "$tmp" >> "$LEDGER_FILE" && rm -f "$p"
  set -- $(cat "$counts" 2>/dev/null) 0 0
  rm -f "$tmp" "$counts"
  printf '%s\n' "$today" > "$mark.tmp.$$" && mv "$mark.tmp.$$" "$mark"
  rmdir "$lock" 2>/dev/null
  echo "INFO ledger pruned: $1 line(s) older than $keep days collapsed into $2 (one per project and key)"
  return 0
}

limits_hit() {
  local now until reset=""
  ap_write "limit-until" || return 1
  now=$(ap_now)
  _snap_read || true
  if [ "${1:-five_hour}" = seven_day ]; then
    until=$((now + 21600)); reset=$SNAP_SD_RESET
  else
    until=$((now + 1800)); reset=$SNAP_FH_RESET
  fi
  if [ -n "$reset" ] && [ "$reset" -gt "$now" ]; then until=$reset; fi
  mkdir -p "$AP_HOME" || return 1
  printf '%s\n' "$until" > "$LIMIT_UNTIL_FILE.tmp.$$" && mv "$LIMIT_UNTIL_FILE.tmp.$$" "$LIMIT_UNTIL_FILE"
}

# limits_hit_window <stream-json> [<log>]: five_hour | seven_day — which window a session or the probe hit
limits_hit_window() {
  local f=$1 log=${2:-} w
  w=$(jq -R -r -s '
    def rejected: (. // "allowed") as $s | $s != "allowed" and $s != "allowed_warning";
    def win: if startswith("seven_day") then "seven_day" elif startswith("five_hour") then "five_hour" else "" end;
    [split("\n")[] | fromjson? | select(type == "object" and .type == "rate_limit_event") | .rate_limit_info
     | select(type == "object")] as $ev
    | ([$ev[] | select(.status | rejected)] | last // {} | (.rateLimitType // "") | tostring | win) as $t
    | if $t != "" then $t
      else ([$ev[] | [(.unifiedWindows // {}) | to_entries[] | select((.value | type) == "object")
                     | select(.value.status | rejected) | .key | tostring | win | select(. != "")]
             | select(length > 0)] | last // []) as $u
      | if any($u[]; . == "seven_day") then "seven_day" elif ($u | length) > 0 then "five_hour" else "" end
      end' "$f" 2>/dev/null)
  if [ -z "$w" ]; then
    if { cat "$log" 2>/dev/null
         jq -R -r 'fromjson? | select(type == "object" and .type == "result") | (.result // "" | tostring), (.errors // [])[]?' "$f" 2>/dev/null
       } | grep -qi 'weekly limit'; then w=seven_day; else w=five_hour; fi
  fi
  echo "$w"
}

limits_snapshot_from_stream() {
  local f=$1 snap
  ap_write "the snapshot $LIMITS_FILE" || return 0
  [ -f "$f" ] || return 0
  snap=$(jq -R -c 'fromjson? | select(type == "object" and .type == "rate_limit_event")
                   | .rate_limit_info.unifiedWindows // empty' "$f" 2>/dev/null | tail -n 1)
  [ -n "$snap" ] || return 0
  snap=$(printf '%s' "$snap" | jq -c --argjson w "$(ap_now)" '
    def win: select(type == "object" and (.utilization | type) == "number" and (.resetsAt | type) == "number")
             | {used_percentage: ((.utilization * 10000 | round) / 100), resets_at: (.resetsAt | floor)};
    {written: $w}
    + (if .five_hour then {five_hour: (.five_hour | win)} else {} end)
    + (if .seven_day then {seven_day: (.seven_day | win)} else {} end)
    | with_entries(select(.value != null))' 2>/dev/null) || return 0
  case "$snap" in *five_hour*|*seven_day*) ;; *) return 0 ;; esac
  mkdir -p "$(dirname "$LIMITS_FILE")" || return 0
  printf '%s\n' "$snap" > "$LIMITS_FILE.tmp.$$" && mv "$LIMITS_FILE.tmp.$$" "$LIMITS_FILE"
}

limits_probe() {
  local u out log result cost sid st t=${REGENT_AUTOPILOT_PROBE_TIMEOUT:-120}
  # fresh, unless an expiring window needs a younger reading: a 15 min old one says little about the last 30 min
  if limits_snapshot_fresh; then
    { [ "${CFG_LIMITS_EXPIRE:-off}" != off ] && _expire_near; } \
      || { [ "${CFG_LIMITS_WEEKLY_EXPIRE:-off}" != off ] && _weekly_expire_near; } || return 0
    [ $(( $(ap_now) - SNAP_WRITTEN )) -gt "$(_expire_age)" ] || return 0
  fi
  if u=$(_limit_until) && [ "$u" -gt "$(ap_now)" ]; then return 0; fi
  ap_write "the probe (claude)" || return 0
  command -v claude >/dev/null 2>&1 || { echo "INFO probe skipped: claude not on PATH"; return 0; }
  mkdir -p "$AP_HOME" || return 0
  out="$AP_HOME/probe.jsonl"; log="$AP_HOME/probe.log"
  # the env of a step: no API key (the subscription's limits are the point), no tracker secrets.
  # In a subshell, as run_session (step.sh): it has no EXIT trap, so a watchdog killed before it set its own TERM trap
  # (claude ended at once) cannot run the tick's one, which removes the project's lock and TICK_TMP
  (
    env -u ANTHROPIC_API_KEY -u REGENT_TRACKER_TOKEN -u REGENT_TRELLO_KEY -u REGENT_JIRA_EMAIL \
      claude -p "Reply: ok" --model haiku --output-format stream-json --verbose --max-turns 1 --tools "" \
      --setting-sources "" < /dev/null > "$out" 2> "$log" &
    pid=$!
    ( trap 'kill "${sp:-}" 2>/dev/null; exit 0' TERM; sleep "$t" & sp=$!; wait "$sp"; kill "$pid" 2>/dev/null ) &
    watchdog=$!
    wait "$pid" 2>/dev/null
    kill "$watchdog" 2>/dev/null; wait "$watchdog" 2>/dev/null
  )
  limits_snapshot_from_stream "$out"
  result=$(jq -R -r 'fromjson? | select(type == "object" and .type == "result")
                     | "\(.total_cost_usd // 0) \(.session_id // "-")"' "$out" 2>/dev/null | tail -n 1)
  if [ -n "$result" ]; then
    set -- $result; cost=$1; sid=$2
    limits_record - probe "$cost" "$sid"
    echo "INFO probe: snapshot refreshed, cost \$$(LC_ALL=C awk -v c="$cost" 'BEGIN { printf "%.4f", c }')"
  else
    echo "INFO probe failed (no result, see $log) — the ledger decides"
  fi
  # the account is blocked already: the step would hit the limit at once — stop until the window resets
  st=$(jq -R -r 'fromjson? | select(type == "object" and .type == "rate_limit_event")
                 | "\(.rate_limit_info.status // "allowed") \(.rate_limit_info.rateLimitType // "-")"' "$out" 2>/dev/null | tail -n 1)
  if [ -n "$st" ]; then
    set -- $st
    case "$1" in
      allowed|allowed_warning) ;;
      *) limits_hit "$(limits_hit_window "$out" "$log")"
         echo "INFO probe: rate limit $1 (${2:--}) — no step until $(ap_date "$(_limit_until)" '%Y-%m-%d %H:%M')" ;;
    esac
  fi
  return 0
}

# _ago <seconds>: "N s|min|h"
_ago() {
  if [ "$1" -lt 120 ]; then echo "$1 s"
  elif [ "$1" -lt 7200 ]; then echo "$(( $1 / 60 )) min"
  else echo "$(( $1 / 3600 )) h"; fi
}

limits_report() {
  local now age stop sums phase=${AUTOPILOT_PHASE:-window}
  now=$(ap_now)
  stop=$CFG_LIMITS_FIVE_HOUR_STOP
  [ "$phase" = window ] || stop=$CFG_LIMITS_FIVE_HOUR_STOP_OUTSIDE
  if _snap_read; then
    age=$(( now - SNAP_WRITTEN ))
    if _snap_young; then echo "snapshot: $(_ago "$age") old (written $(ap_date "$SNAP_WRITTEN" '%Y-%m-%d %H:%M'))"
    else echo "snapshot: stale, $(_ago "$age") old (max $CFG_LIMITS_SNAPSHOT_MAX_AGE s) — ignored"; fi
    _report_window five_hour "$SNAP_FH_USED" "$SNAP_FH_RESET" "$stop" "$now" "stop $stop% ($phase)"
    _report_window seven_day "$SNAP_SD_USED" "$SNAP_SD_RESET" "$CFG_LIMITS_WEEKLY_STOP" "$now" "stop $CFG_LIMITS_WEEKLY_STOP%"
  else
    echo "snapshot: none ($LIMITS_FILE)"
  fi
  sums=$(_ledger_sums)
  set -- $sums
  _budgets
  echo "ledger: last 5 h \$$1 of \$$B5 · last 7 days \$$2 of \$$B7$( [ "$B5_SRC$B7_SRC" = budget.five_hour_usdbudget.weekly_usd ] || echo " (budgets: $B5_SRC, $B7_SRC — every project of this machine)")"
  limits_check
  if [ -n "$LIMITS_UNTIL" ]; then
    echo "remaining: \$$LIMITS_REMAINING (reason: $LIMITS_REASON, until $(ap_date "$LIMITS_UNTIL" '%Y-%m-%d %H:%M'))"
  else
    echo "remaining: \$$LIMITS_REMAINING (reason: $LIMITS_REASON)"
  fi
  _expire_report
  [ "$CFG_LIMITS_WEEKLY_EXPIRE" = off ] || _weekly_expire_report
}

# _weekly_expire_report: `weekly expire: <fit|step> — the weekly window resets in <n> min[ (expiring: …)]`, as
# _expire_report; only with limits.weekly_expire on
_weekly_expire_report() {
  local now line
  now=$(ap_now)
  line="weekly expire: $CFG_LIMITS_WEEKLY_EXPIRE"
  if _snap_read && [ -n "$SNAP_SD_RESET" ] && [ "$SNAP_SD_RESET" -gt "$now" ]; then
    line="$line — the weekly window resets in $(( (SNAP_SD_RESET - now + 59) / 60 )) min"
    if limits_weekly_expiring; then
      line="$line (expiring: the last $CFG_LIMITS_WEEKLY_EXPIRE_MINUTES min, factor 1.0$( [ "$CFG_LIMITS_WEEKLY_EXPIRE" = step ] && echo ", a tick in the window stops at $CFG_LIMITS_WEEKLY_EXPIRE_STOP%"))"
    fi
  else
    line="$line — no weekly reset ahead in the snapshot"
  fi
  echo "$line"
}

# _expire_report: `expire: <off|fit|step> — the five-hour window resets in <n> min[ (expiring)][, the extra step used
# for this reset]` — the reset from the snapshot as it is (stale or not); expiring: limits_expiring now
_expire_report() {
  local now line r="" t=""
  now=$(ap_now)
  line="expire: $CFG_LIMITS_EXPIRE"
  if _snap_read && [ -n "$SNAP_FH_RESET" ] && [ "$SNAP_FH_RESET" -gt "$now" ]; then
    line="$line — the five-hour window resets in $(( (SNAP_FH_RESET - now + 59) / 60 )) min"
    if [ "$CFG_LIMITS_EXPIRE" != off ]; then
      limits_expiring && line="$line (expiring: the last $CFG_LIMITS_EXPIRE_MINUTES min, factor 1.0)"
      if [ "$CFG_LIMITS_EXPIRE" = step ] && [ -f "$EXPIRE_FILE" ]; then
        { IFS=$'\t' read -r r t < "$EXPIRE_FILE"; } 2>/dev/null
        [ "$r" = "$SNAP_FH_RESET" ] && line="$line, the extra step used for this reset"
      fi
    fi
  else
    line="$line — no five-hour reset ahead in the snapshot"
  fi
  echo "$line"
}

# _report_window <name> <used> <resets_at> <stop> <now> <stop text>
_report_window() {
  if [ -z "$2" ]; then echo "  $1: absent"; return; fi
  if [ -n "$3" ] && [ "$3" -gt "$5" ]; then
    echo "  $1: $2% used, resets $(ap_date "$3" '%Y-%m-%d %H:%M'), $6"
  else
    echo "  $1: $2% used, reset passed — ignored"
  fi
}
