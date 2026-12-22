#!/usr/bin/env bash
# shadow.sh — autopilot shadow mode and the estimate report (docs/autopilot.md#trying-it-without-risk).
#
# Sourced by scripts/autopilot.sh before limits.sh (not run on its own). Shadow mode (`mode = shadow` in
# ai/autopilot.conf, or `tick --shadow` for one tick) runs the tick up to the PICK line — the gate, the limits, the
# queue, the choice — and then writes nothing anywhere but <autopilot home>/shadow/<project>-<sum>/: no claim, no
# label, no comment, no push, no worktree, no session, no probe. A picked step is assumed to succeed at its
# estimate: the pick goes into state.tsv and into a shadow ledger, which the limits read instead of the real one,
# so the next shadow tick picks the following step. The guarantee is ap_write: every call that writes outside the
# autopilot home goes through it, and in shadow mode it refuses loudly.
#
# Files in <autopilot home>/shadow/<project>-<sum>/:
#   state.tsv   key <TAB> change <TAB> step assumed done <TAB> estimate (USD) <TAB> epoch — one line per pick
#   ledger.tsv  the shadow ledger, the format of the real one (session id `shadow`, the tick id); never pruned
#   shadow.log  epoch <TAB> date <TAB> window <TAB> line — the PICK / SKIP / SHADOW / BLOCK / TICK lines of each tick
#   expire.used the step allowance's marker of limits.expire = step (limits.sh), in place of <autopilot home>/expire.used
#
# Functions:
#   ap_write <what>              (config.sh) 0 in live mode; in shadow mode prints `ERROR shadow mode: <what> refused …` to stderr,
#                                logs it, returns 97. Called by every writing call: the tracker verbs other than list,
#                                show, comments, mr-open; worktree_for, push_branch, approve_change, the worktree
#                                removal, step_run, run_session, select_run, the probe, limits_record, limits_hit,
#                                the snapshot writer
#   shadow_on                    (config.sh) 0 in shadow mode
#   shadow_start                 enters shadow mode for this process (AP_SHADOW=1, read-only): SHADOW_DIR, LEDGER_FILE
#                                → the shadow ledger, EXPIRE_FILE → the shadow marker
#   shadow_known <key>           0 when state.tsv holds the issue; SHADOW_CHANGE
#   shadow_next <key> <labels> <approved> [autonomy]
#                                (autonomy: the issue's effective one, default the config's) the issue's next shadow step from state.tsv: NEXT, SHADOW_TASK (apply: the task
#                                number); 1 with SHADOW_WHY when it has none (delivered, parked, waiting for approval).
#                                (triage, assumed ready →) propose → (autonomy = spec: spec-review → approve once the issue carries
#                                regent-approved) → apply × the size's task count (S 2, M 6, L 10) → verify → deliver
#   shadow_open_mrs              issues whose shadow run opened an MR or a draft MR
#   shadow_run                   records the pick (state.tsv, the shadow ledger); prints `SHADOW <key> <step> …`
#   shadow_log <line…>           appends lines to shadow.log with the epoch, the date and the window
#   shadow_report [--since YYYY-MM-DD]   the `autopilot.sh shadow-report` text; per window
#                                `expiring: <n> picks (fit <a>, step <b>)` when limits.expire is on or one of its PICK
#                                lines carries expire=, `expiring week: …` the same for weekly_expire; it ends with `Not simulated: <the park rules that are on>, the
#                                write profiles — …`: shadow has no session, no diff to judge
#   shadow_reset                 removes the project's shadow directory
#   estimates_report             the `autopilot.sh estimates` text: per command, size and model (the PICK line's
#                                model=, none → default), the estimate at pick time (the PICK lines of ticks.log)
#                                against the actual spend (the TICK line that follows); a SUGGEST line — only from the
#                                samples of the model the current route gives that command and size (step.sh
#                                route_for) — names the key that takes the new default (estimate.<command>.<size>)

SHADOW_RATIO_LOW=0.7
SHADOW_RATIO_HIGH=1.5
SHADOW_MIN_SAMPLES=5

# shadow_on and ap_write live in config.sh: limits.sh and step.sh call ap_write and are sourced without this file
# by their own tests.

_shadow_dir() { echo "$AP_HOME/shadow/$(basename "$(project_dir)")"; }

shadow_start() {
  shadow_on && return 0
  readonly AP_SHADOW=1
  SHADOW_DIR=$(_shadow_dir)
  SHADOW_STATE="$SHADOW_DIR/state.tsv"
  SHADOW_LOG="$SHADOW_DIR/shadow.log"
  LEDGER_FILE="$SHADOW_DIR/ledger.tsv"
  # the step allowance of limits.expire = step: the shadow tick's own marker; the real expire.used stays (ap_write)
  EXPIRE_FILE="$SHADOW_DIR/expire.used"
  mkdir -p "$SHADOW_DIR" || { echo "ERROR cannot create $SHADOW_DIR"; return 1; }
}

# _shadow_window <epoch>: the window the tick belongs to — its start (`YYYY-MM-DD HH:MM`), or `outside <date>`
_shadow_window() {
  local b
  if in_window "$1" && b=$(window_bounds "$1"); then ap_date "${b%% *}" '%Y-%m-%d %H:%M'
  else echo "outside $(ap_date "$1" '%Y-%m-%d')"; fi
}

shadow_log() {
  local now day win l
  [ -n "${SHADOW_LOG:-}" ] || return 0
  now=$(ap_now); day=$(ap_date "$now" '%Y-%m-%d')
  if [ -z "${CFG_SCHEDULE_WINDOW:-}" ]; then win="outside $day"
  elif [ "${_SHADOW_WIN_AT:-}" = "$now" ]; then win=$_SHADOW_WIN
  else win=$(_shadow_window "$now"); _SHADOW_WIN_AT=$now; _SHADOW_WIN=$win; fi
  for l in "$@"; do printf '%s\t%s\t%s\t%s\n' "$now" "$day" "$win" "$l"; done >> "$SHADOW_LOG"
}

shadow_known() {
  SHADOW_CHANGE=""
  [ -f "${SHADOW_STATE:-}" ] || return 1
  SHADOW_CHANGE=$(awk -F '\t' -v k="$1" '$1 == k { c = $2 } END { print c }' "$SHADOW_STATE")
  [ -n "$SHADOW_CHANGE" ]
}

_shadow_tasks() { case "$1" in S) echo 2 ;; L) echo 10 ;; *) echo 6 ;; esac; }

shadow_next() {
  local key=$1 labels=$2 approved=$3 autonomy=${4:-$CFG_AUTONOMY} last applies size n
  NEXT=""; SHADOW_TASK=""; SHADOW_WHY=""
  set -- $(awk -F '\t' -v k="$key" '$1 == k { last = $3; if ($3 == "apply") a++ } END { print (last == "" ? "-" : last), a + 0 }' "$SHADOW_STATE")
  last=$1; applies=$2
  size=$(_size_label "$labels"); [ -n "$size" ] || size=M
  n=$(_shadow_tasks "$size")
  case "$last" in
    -|triage) NEXT=propose ;;   # a shadow triage is assumed ready
    propose) if [ "$autonomy" = spec ]; then NEXT=spec-review; else NEXT=apply; fi ;;
    spec-review)
      if [ "$approved" = 1 ]; then NEXT=approve
      else SHADOW_WHY="shadow: $L_SPEC (waiting for $L_APPROVED)"; return 1; fi ;;
    approve) NEXT=apply ;;
    apply) if [ "$applies" -lt "$n" ]; then NEXT=apply; else NEXT=verify; fi ;;
    verify) if [ "$CFG_ARCHIVE" = in-mr ]; then NEXT=archive; else NEXT=deliver; fi ;;   # in-mr: the archive session, then the MR
    archive) NEXT=deliver ;;
    deliver) SHADOW_WHY="shadow: delivered (the MR would be open)"; return 1 ;;
    *) SHADOW_WHY="shadow: $last (a person would decide)"; return 1 ;;
  esac
  [ "$NEXT" = apply ] && SHADOW_TASK=$((applies + 1))
  return 0
}

shadow_open_mrs() {
  [ -f "${SHADOW_STATE:-}" ] || { echo 0; return 0; }
  awk -F '\t' '$3 == "spec-review" || $3 == "deliver" { k[$1] = 1 } END { for (x in k) n++; print n + 0 }' "$SHADOW_STATE"
}

shadow_run() {
  local now
  shadow_on || { echo "ERROR shadow_run outside shadow mode"; return 2; }
  now=$(ap_now)
  TICK_KEY=$PICK_KEY; TICK_STEP=$PICK_STEP; TICK_OUTCOME=shadow
  printf '%s\t%s\t%s\t%s\t%s\n' "$PICK_KEY" "$PICK_CHANGE" "$PICK_STEP" "$PICK_EST" "$now" >> "$SHADOW_STATE"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$now" "$(basename "$(pwd)")" "$PICK_KEY" "$PICK_STEP" "$PICK_EST" shadow \
    "${REGENT_AUTOPILOT_TICK:--}" >> "$LEDGER_FILE"
  echo "SHADOW $PICK_KEY $PICK_STEP assumed done at est=$PICK_EST — no claim, no label, no comment, no worktree, no session"
  shadow_log "SHADOW $PICK_KEY $PICK_STEP est=$PICK_EST"
  return 0
}

shadow_reset() {
  local d
  d=$(_shadow_dir)
  if [ -d "$d" ]; then rm -rf "$d"; echo "INFO shadow state removed: $d"
  else echo "INFO no shadow state ($d)"; fi
}

shadow_report() {
  local since="" d log
  while [ $# -gt 0 ]; do
    case "$1" in
      --since) since=${2:-}; shift ;;
      *) echo "ERROR shadow-report: unknown argument '$1'"; return 2 ;;
    esac
    shift
  done
  case "$since" in ''|[0-9][0-9][0-9][0-9]-[0-1][0-9]-[0-3][0-9]) ;; *) echo "ERROR --since: '$since' is not YYYY-MM-DD"; return 2 ;; esac
  d=$(_shadow_dir); log="$d/shadow.log"
  if [ ! -s "$log" ]; then echo "INFO no shadow ticks yet ($log) — set mode = shadow, or run tick --shadow"; return 0; fi
  _budgets
  echo "shadow report: $(basename "$(pwd)")${since:+ since $since} — budgets \$$B5 per 5 h, \$$B7 per 7 days"
  # the ledger first (the budgets' rolling sums), then the log, one block per window in order of appearance
  { [ -f "$d/ledger.tsv" ] && awk -F '\t' '{ print "L\t" $1 "\t" $5 }' "$d/ledger.tsv"
    awk -F '\t' -v s="$since" '{ w = $3; sub(/^outside /, "", w) } s == "" || substr(w, 1, 10) >= s { print "G\t" $0 }' "$log"; } \
  | LC_ALL=C awk -F '\t' -v b5="$B5" -v b7="$B7" -v xon="$( [ "${CFG_LIMITS_EXPIRE:-off}" = off ] || echo 1)" \
      -v won="$( [ "${CFG_LIMITS_WEEKLY_EXPIRE:-off}" = off ] || echo 1)" '
    function sum_in(from, to,    i, s) { s = 0; for (i = 1; i <= nl; i++) if (le[i] > from && le[i] <= to) s += lc[i]; return s }
    function fmt(w,    out, i, k, br) {
      out = sprintf("%s  ticks %d · steps %d", w, ticks[w], steps[w])
      if (steps[w]) { br = ""; for (i = 1; i <= ns; i++) { k = w SUBSEP sn[i]; if (k in sc) br = br (br == "" ? "" : ", ") sn[i] " " sc[k] }; out = out " (" br ")" }
      out = out sprintf(" · est $%.2f\n", est[w])
      out = out sprintf("  would reach an MR: %d%s · draft MR (spec-review): %d%s\n", mr[w], (mrk[w] == "" ? "" : " (" mrk[w] ")"), dr[w], (drk[w] == "" ? "" : " (" drk[w] ")"))
      out = out sprintf("  budgets: peak 5 h $%.2f of $%s · 7 days $%.2f of $%s\n", peak[w], b5, wk[w], b7)
      br = ""; for (k in bc) { split(k, p, SUBSEP); if (p[1] == w) br = br (br == "" ? "" : ", ") p[2] " " bc[k] }
      out = out sprintf("  blocked by limits: %d%s", blocked[w], (br == "" ? "" : " (" br ")"))
      if (xon || xn[w]) out = out sprintf("\n  expiring: %d picks (fit %d, step %d)", xn[w], xf[w], xs[w])
      if (won || yn[w]) out = out sprintf("\n  expiring week: %d picks (fit %d, step %d)", yn[w], yf[w], yn[w] - yf[w])
      return out
    }
    $1 == "L" { nl++; le[nl] = $2; lc[nl] = $3; next }
    $1 == "G" {
      e = $2; w = $4; line = $5
      if (!(w in ticks)) { nw++; wo[nw] = w; ticks[w] = 0 }
      nf = split(line, f, " ")
      if (f[1] == "TICK") { ticks[w]++; T++ }
      else if (f[1] == "PICK") {
        steps[w]++; S++; k = w SUBSEP f[3]; sc[k]++; if (!(f[3] in seen)) { seen[f[3]] = 1; ns++; sn[ns] = f[3] }
        v = f[4]; sub(/^est=/, "", v); est[w] += v; E += v
        if (f[3] == "deliver") { mr[w]++; M++; mrk[w] = mrk[w] (mrk[w] == "" ? "" : ", ") f[2] }
        if (f[3] == "spec-review") { dr[w]++; D++; drk[w] = drk[w] (drk[w] == "" ? "" : ", ") f[2] }
        # the expiring window (limits.expire): the pick line ends expire=fit | expire=step
        for (i = 5; i <= nf; i++) if (f[i] == "expire=fit" || f[i] == "expire=step") { xn[w]++; if (f[i] == "expire=fit") xf[w]++; else xs[w]++ }
        # the expiring weekly window (limits.weekly_expire): weekly_expire=fit | weekly_expire=step
        for (i = 5; i <= nf; i++) if (f[i] == "weekly_expire=fit" || f[i] == "weekly_expire=step") { yn[w]++; if (f[i] == "weekly_expire=fit") yf[w]++ }
        p5 = sum_in(e - 18000, e); if (p5 > peak[w]) peak[w] = p5
        wk[w] = sum_in(e - 604800, e)
      }
      else if (f[1] == "BLOCK") { blocked[w]++; B++; bc[w SUBSEP f[2]]++ }
    }
    END {
      for (i = 1; i <= nw; i++) print fmt(wo[i])
      printf "total: %d windows · %d ticks · %d steps · est $%.2f · %d MR · %d draft MR · %d blocked by limits\n", nw, T, S, E, M, D, B
    }'
  _shadow_not_simulated
}

# _shadow_not_simulated: what a shadow night cannot see — the park rules that are on (rules.sh rule_active) and the
# write profiles judge the diff of a session; shadow has no session, so it guesses no findings
_shadow_not_simulated() {
  local r keys=""
  for r in dependencies:'dependencies = park' db_tasks:'db_tasks = park' scope:'scope = park' security:'security_stage = required'; do
    rule_active "${r%%:*}" && keys="$keys${r#*:}, "
  done
  echo "Not simulated: ${keys}the write profiles — a live night parks where their findings appear; shadow assumes every step succeeds"
}

# --- estimates ---------------------------------------------------------------------------------------------------
# _est_default <step> <size>: the fallback estimate of select_estimate (apply: per task) — propose, apply and verify
# from the keys estimate.<step>.<S|M|L> (an unknown size → M; the built-in value when the config is not loaded),
# rework and archive built in (no SUGGEST covers them)
_est_default() {
  local z=${2:-M}
  case "$z" in S|M|L) ;; *) z=M ;; esac
  case "$1:$z" in
    propose:S) echo "${CFG_ESTIMATE_PROPOSE_S:-2.00}" ;; propose:M) echo "${CFG_ESTIMATE_PROPOSE_M:-4.00}" ;;
    propose:L) echo "${CFG_ESTIMATE_PROPOSE_L:-8.00}" ;;
    apply:S) echo "${CFG_ESTIMATE_APPLY_S:-1.50}" ;; apply:M) echo "${CFG_ESTIMATE_APPLY_M:-1.50}" ;;
    apply:L) echo "${CFG_ESTIMATE_APPLY_L:-1.50}" ;;
    verify:S) echo "${CFG_ESTIMATE_VERIFY_S:-2.00}" ;; verify:M) echo "${CFG_ESTIMATE_VERIFY_M:-3.00}" ;;
    verify:L) echo "${CFG_ESTIMATE_VERIFY_L:-5.00}" ;;
    rework:S) echo 1.00 ;; rework:L) echo 2.50 ;; rework:*) echo 1.50 ;;
    archive:S) echo 1.00 ;; archive:L) echo 2.50 ;; archive:*) echo 1.50 ;;
    *) echo 0.00 ;;
  esac
}

estimates_report() {
  local f="$AP_HOME/ticks.log" proj pairs
  proj=$(basename "$(pwd)")
  [ -s "$f" ] || { echo "INFO no ticks yet ($f)"; return 0; }
  # a PICK line, then the TICK line of the same project: est from the PICK, the actual spend from the TICK.
  # Only the sessions (propose, apply, verify) whose step ran to an outcome other than limit.
  pairs=$(awk -v p="$proj" '
    $2 != p { next }
    $3 == "PICK" { k = $4; s = $5; e = $6; z = "M"; m = "default"; sub(/^est=/, "", e)
      for (i = 7; i <= NF; i++) {
        if ($i ~ /^size=/) { z = $i; sub(/^size=/, "", z) }
        if ($i ~ /^model=/) { m = $i; sub(/^model=/, "", m) }
      }
      pk = 1; next }
    $3 == "TICK" {
      if (pk) {
        st = ""; oc = ""; sp = ""; pi = ""
        for (i = 4; i <= NF; i++) {
          if ($i ~ /^step=/) { st = substr($i, 6) } else if ($i ~ /^outcome=/) { oc = substr($i, 9) }
          else if ($i ~ /^spent=/) { sp = substr($i, 7) } else if ($i ~ /^picked=/) { pi = substr($i, 8) }
        }
        if (pi == k && st == s && (s == "propose" || s == "apply" || s == "verify") && oc != "-" && oc != "limit" && oc != "")
          printf "%s\t%s\t%s\t%s\t%s\n", s, z, m, e, sp
      }
      pk = 0 }' "$f")
  if [ -z "$pairs" ]; then echo "INFO no session picked and run in $f for $proj yet"; return 0; fi
  printf '%-8s %-4s %-10s %7s %9s %11s %6s\n' command size model samples "median est" "median actual" ratio
  # D lines: the fallback default of a command and size, and the model its current route gives (default: no --model)
  { for c in propose apply verify; do for z in S M L; do
      route_for "$c" "$z"
      printf 'D\t%s\t%s\t%s\t%s\n' "$c" "$z" "$(_est_default "$c" "$z")" "${ROUTE_MODEL:-default}"
    done; done
    printf '%s\n' "$pairs" | LC_ALL=C sort -t "$TAB" -k1,1 -k2,2 -k3,3; } | LC_ALL=C awk -F '\t' \
      -v lo="$SHADOW_RATIO_LOW" -v hi="$SHADOW_RATIO_HIGH" -v min="$SHADOW_MIN_SAMPLES" -v cf="$CONFIG_FILE" '
    function med(a, n,    i, j, t) {
      for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] > t; j--) a[j + 1] = a[j]; a[j + 1] = t }
      return (n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2
    }
    function flush(   me, ma, r, c, z, m, d) {
      if (!n) return
      me = med(es, n); ma = med(ac, n); r = (me > 0) ? ma / me : 0
      split(g, kz, SUBSEP); c = kz[1]; z = kz[2]; m = kz[3]
      printf "%-8s %-4s %-10s %7d %9.2f %11.2f %6.2f\n", c, z, m, n, me, ma, r
      # only the samples of the model the route gives now: runs on another model do not set the key
      if (n >= min && me > 0 && (r < lo || r > hi) && m == rm[c SUBSEP z]) {
        d = def[c SUBSEP z] + 0
        printf "SUGGEST %s %s: ratio %.2f outside %s-%s over %d samples — default $%.2f%s → $%.2f — set estimate.%s.%s = %.2f in %s\n", c, z, r, lo, hi, n, d, (c == "apply" ? " per task" : ""), d * r, c, z, d * r, cf
      }
      n = 0; split("", es); split("", ac)
    }
    $1 == "D" { def[$2 SUBSEP $3] = $4; rm[$2 SUBSEP $3] = $5; next }
    { k = $1 SUBSEP $2 SUBSEP $3; if (k != g) { flush(); g = k } n++; es[n] = $4 + 0; ac[n] = $5 + 0 }
    END { flush() }'
}
