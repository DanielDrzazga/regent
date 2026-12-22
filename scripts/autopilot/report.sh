#!/usr/bin/env bash
# report.sh — the autopilot morning report: what happened in a window, in markdown (docs/autopilot.md#the-morning-report).
#
# Sourced by scripts/autopilot.sh after select.sh (not run on its own), in the project root. Built from ticks.log (this
# project's TICK and MR lines inside the window), the ledger and one tracker `list` call. Sections, in this order, an
# empty one left out: "Needs you" (regent-needs-human with the number of questions, regent-spec-review without
# regent-approved with the draft MR), "Delivered" (the MRs of the window's deliver steps), "In progress"
# (regent-working; for an issue this host did not pick in the window, at most 10 per report, one `comments`
# call adds what another host last said on it: ` — on <host>: <line> (<created>)`, select.sh host_last), "Failed" (regent-failed with the reason; ticks that ended with exit 2), "Spend" (the window, the
# 5 h and 7 day ledger sums at the window's end against the budgets, the steps picked in the expiring weekly window), "Limits" (ticks blocked by limits and for how
# long), "Next" (the runnable queue and its estimate). A window without activity (no step picked, no tick blocked or
# failed, no spend) is one line. A window belongs to the day it starts on (22:00-07:00 of the 16th → the 16th).
#
# The first live tick after a window ended (once per window: the marker <project>-<sum>/report.last holds the start
# day of the last reported window) writes <autopilot home>/reports/<project>-<YYYY-MM-DD>.md, then, by `report`:
# tracker — a comment on the issue "Regent autopilot report" (created once, without the opt-in label; its key in
# <project>-<sum>/report-issue); webhook — POST {"text": "<report>"} to REGENT_REPORT_WEBHOOK (Slack-compatible;
# curl, 10 s timeout, the URL on curl's stdin, never printed). A failed delivery is logged (WARN, a REPORT line in
# ticks.log), never changes the tick's exit code and is retried: <project>-<sum>/report.pending (`<date> <target> <tries>
# <next epoch>`); each live tick re-delivers the stored file once its time has come (15 min, 1 h, 4 h), success logs
# `REPORT <date> <target> retry <n>`, the third failed retry or a newer window's report gives up (`REPORT … gave up`,
# a WARN). Not in shadow mode, not while disabled or stopped.
#
# Functions:
#   report_due <now>              0 when the last window that ended at or before <now> has no report yet; sets
#                                 REPORT_START REPORT_END
#   report_build <start> <end>    the report text for the window [start, end) on stdout (one `list` call)
#   report_run                    builds the due report, writes the file and the marker, delivers it by `report`
#                                 (a failed delivery → report.pending)
#   report_retry <now>            a pending delivery whose time has come: the stored file again, the backoff, the give-up
#   report_drop_pending <date>    the pending delivery of an older window given up (the report of <date> is due)
#   report_cmd [--window YYYY-MM-DD]   `autopilot.sh report`: the report of the window that starts on that day (default:
#                                 the last window that ended) on stdout — no file, no marker, no delivery
# Environment: REGENT_REPORT_WEBHOOK — the webhook URL (env file; report = webhook).

REPORT_TITLE="Regent autopilot report"
BQ='`'   # a backtick for the awk programs (one inside $( ) breaks the parse of bash 3.2)

_report_marker() { echo "$(project_dir)/report.last"; }
_report_issue_file() { echo "$(project_dir)/report-issue"; }

# _win_last_ended <now>: "<start> <end>" of the last window that ended at or before <now> (looks back 8 days)
_win_last_ended() {
  local now=$1 x b e last="" i=0 back
  for back in 2 8; do
    x=$((now - back * 86400)); i=0
    while [ "$i" -lt 12 ] && b=$(window_bounds "$x"); do
      e=${b#* }
      [ "$e" -le "$now" ] || break
      last=$b; x=$e; i=$((i + 1))
    done
    [ -n "$last" ] && { echo "$last"; return 0; }
  done
  return 1
}

# _day_epoch <YYYY-MM-DD>: the epoch of noon of that local day
_day_epoch() {
  ap_date 0 '%s' >/dev/null
  if [ "$AP_DATE_GNU" = 1 ]; then date -d "$1 12:00" +%s 2>/dev/null
  else date -j -f '%Y-%m-%d %H:%M:%S' "$1 12:00:00" +%s 2>/dev/null; fi
}

# _win_of_day <YYYY-MM-DD>: "<start> <end>" of the window that starts on that day
_win_of_day() {
  local d=$1 x b s i=0
  x=$(_day_epoch "$d") || return 1
  [ -n "$x" ] || return 1
  x=$((x - 86400))
  while [ "$i" -lt 6 ] && b=$(window_bounds "$x"); do
    s=${b% *}
    case "$(ap_date "$s" '%Y-%m-%d')" in
      "$d") echo "$b"; return 0 ;;
    esac
    [ "$(ap_date "$s" '%Y-%m-%d')" \> "$d" ] && return 1
    x=${b#* }; i=$((i + 1))
  done
  return 1
}

report_due() {
  local b d last=""
  REPORT_START=""; REPORT_END=""
  shadow_on && return 1
  b=$(_win_last_ended "$1") || return 1
  d=$(ap_date "${b% *}" '%Y-%m-%d')
  [ -f "$(_report_marker)" ] && read -r last < "$(_report_marker)"
  [ -n "$last" ] && ! [ "$d" \> "$last" ] && return 1
  REPORT_START=${b% *}; REPORT_END=${b#* }
  return 0
}

# _issue_ref <key>: "#12", the Trello card key or the Jira issue key; _issue_link <key>: its URL (empty when unknown)
_issue_ref() { case "$CFG_TRACKER" in trello|jira) echo "$1" ;; *) echo "#$1" ;; esac; }
_issue_link() {
  case "$CFG_TRACKER" in
    github) echo "https://github.com/$CFG_TRACKER_PROJECT/issues/$1" ;;
    gitlab) case "$CFG_TRACKER_PROJECT" in *[!0-9]*) echo "https://$CFG_TRACKER_HOST/$CFG_TRACKER_PROJECT/-/issues/$1" ;; esac ;;
    trello) echo "https://trello.com/c/$1" ;;
    jira) echo "https://$CFG_TRACKER_HOST/browse/$1" ;;
  esac
}
# _issue_md <key> <title>: "[#12](url) title"
_issue_md() {
  local l
  l=$(_issue_link "$1")
  if [ -n "$l" ]; then printf '[%s](%s)' "$(_issue_ref "$1")" "$l"; else printf '%s' "$(_issue_ref "$1")"; fi
  [ -z "${2:-}" ] || printf ' %s' "$2"
}

# _wt_report <key>: the newest .report.md of the issue's worktree on this host (empty when none)
_wt_report() {
  local c
  c=$(_wt_change "$1")
  [ -n "$c" ] || return 0
  ls -t "$(project_dir)/wt/$c/.autopilot/"*.report.md 2>/dev/null | head -n 1
}

# _questions <report>: the numbered items of its NEEDS HUMAN section (of the whole file when it has none)
_questions() {
  [ -f "$1" ] || { echo 0; return 0; }
  awk '/^#+[ \t]*NEEDS HUMAN/ { n = 0; on = 1; next } /^[ \t]*[0-9]+\.[ \t]/ { n++ } END { print n + 0 }' "$1"
}

# _reason <report>: its first line of text, without markdown emphasis, at most 160 characters
_reason() {
  [ -f "$1" ] || return 0
  awk 'NF { gsub(/[*`]/, ""); sub(/^#+[ \t]*/, ""); sub(/^Regent autopilot: /, ""); print substr($0, 1, 160); exit }' "$1"
}

# _tasks_of <key>: "done/total" from the worktree's tasks.md (empty when none) — the archived one when the change was
# archived on its branch (archive = in-mr)
_tasks_of() {
  local c f w
  c=$(_wt_change "$1")
  [ -n "$c" ] || return 0
  w="$(project_dir)/wt/$c"
  for f in "$w/$SD/changes/$c/tasks.md" "$w"/"$SD"/changes/archive/*-"$c"/tasks.md; do [ -f "$f" ] && break; done
  awk '/^[ \t]*- \[[ xX]\] T-[0-9]+/ { t++; if ($0 ~ /- \[[xX]\]/) d++ } END { if (t) printf "%d/%d", d, t }' "$f" 2>/dev/null
}

# _ticks_in <start-iso> <end-iso>: this project's ticks.log lines inside the window, without time and project:
# `<iso> <word> …`
_ticks_in() {
  [ -f "$AP_HOME/ticks.log" ] || return 0
  awk -v p="$(basename "$(pwd)")" -v s="$1" -v e="$2" '$2 == p && $1 >= s && $1 < e { $2 = ""; sub(/  /, " "); print }' \
    "$AP_HOME/ticks.log"
}

# _mr_url <key> <draft|ready>: the newest MR line of the issue in ticks.log
_mr_url() {
  [ -f "$AP_HOME/ticks.log" ] || return 0
  awk -v p="$(basename "$(pwd)")" -v k="$1" -v m="$2" '$2 == p && $3 == "MR" && $4 == k && $5 == m { u = $6 } END { if (u != "" && u != "-") print u }' \
    "$AP_HOME/ticks.log"
}

# _queue_estimate: "<n> <usd>" of the runnable queue — a new issue its whole cycle, one in flight the steps it has left
# (with archive = in-mr the archive session is one of them)
_queue_estimate() {
  local cls prio created key labels title change native size est total=0.00 n=0 per open approved ar
  while IFS="$TAB" read -r cls prio created key labels title change native <&3; do
    [ -n "$key" ] || continue
    n=$((n + 1))
    size=$(_size_label "$labels"); [ -n "$size" ] || size=M
    if _has "$labels" "$L_REVIEW"; then
      est=$(select_estimate rework "$size")   # a rework round's planning session
    elif [ "$cls" = 0 ]; then
      worktree_path "$change"
      approved=0; _has "$labels" "$L_APPROVED" && approved=1
      next_step "$change" "$approved" "$(issue_autonomy "$labels")" >/dev/null
      size=$(_size_of_file "$WT/$(change_rel "$change")/tasks.md"); [ -n "$size" ] || size=$(_size_label "$labels"); [ -n "$size" ] || size=M
      ar=0.00; [ "$CFG_ARCHIVE" != in-mr ] || ar=$(select_estimate archive "$size")
      case "$NEXT" in
        apply) per=$(select_estimate apply "$size"); _status "$change"; open=$(( ${TOTAL:-0} - ${DONE:-0} )); [ "$open" -ge 1 ] || open=1
               est=$(_add "$(_mul "$per" "$open")" "$(select_estimate verify "$size")" "$ar") ;;
        verify) est=$(_add "$(select_estimate verify "$size")" "$ar") ;;
        archive) est=$ar ;;
        propose) est=$(_cycle_estimate "$size") ;;
        *) est=0.00 ;;
      esac
    else
      est=$(_cycle_estimate "$size")
    fi
    total=$(_add "$total" "$est")
  done 3< "$QUEUE"
  echo "$n $total"
}

# The window's lines (stdin: _ticks_in) → the parts of the report. Functions, not $( ) bodies: bash 3.2 misparses
# an awk program with parentheses or a backtick inside a command substitution.
# _last_step <key>: "last step `<step>` (<outcome>)" of the issue's last TICK in the window
_last_step() {
  awk -v k="$1" -v q="$BQ" '
    $2 != "TICK" { next }
    { hit = 0; st = ""; oc = ""
      for (i = 3; i <= NF; i++) {
        if ($i == "picked=" k) hit = 1
        if ($i ~ /^step=/) st = substr($i, 6)
        if ($i ~ /^outcome=/) oc = substr($i, 9)
      }
      if (hit) last = "last step " q st q " (" oc ")" }
    END { print last }'
}

# _ticked <key>: 0 when this host picked the issue in the window (a PICK line, or a TICK line with picked=<key>)
_ticked() {
  awk -v k="$1" '$2 == "PICK" && $3 == k { f = 1 } $2 == "TICK" { for (i = 3; i <= NF; i++) if ($i == "picked=" k) f = 1 }
    END { exit !f }'
}

# _delivered_keys: the issues of the window's deliver outcomes, once each
_delivered_keys() {
  awk '
    $2 != "TICK" { next }
    { pk = ""; oc = ""
      for (i = 3; i <= NF; i++) { if ($i ~ /^picked=/) pk = substr($i, 8); if ($i ~ /^outcome=/) oc = substr($i, 9) }
      if (oc == "deliver" && !(pk in seen)) { seen[pk] = 1; print pk } }'
}

# _limits_lines <end-iso>: the ticks that exited 12 and how long the blocks lasted (a block ends at the next tick
# that did not exit 12, else at <end-iso>); nothing when none
_limits_lines() {
  LC_ALL=C awk -v q="$BQ" -v end="$1" '
    function ep(t,    y, m, d) {
      y = substr(t, 1, 4) + 0; m = substr(t, 6, 2) + 0; d = substr(t, 9, 2) + 0
      if (m <= 2) { y--; m += 12 }
      return (365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * (m - 3) + 2) / 5) + d) * 86400 \
        + substr(t, 12, 2) * 3600 + substr(t, 15, 2) * 60 + substr(t, 18, 2)
    }
    $2 != "TICK" { next }
    $3 == 12 { n++; if (!on) { on = 1; from = ep($1) } next }
    on { secs += ep($1) - from; on = 0 }
    END {
      if (!n) exit
      if (on) secs += ep(end) - from
      m = int(secs / 60)
      printf "- %d tick%s blocked by limits, for ≈ %dh %02dmin — %sautopilot.sh limits%s shows the reason\n", n, (n == 1 ? "" : "s"), int(m / 60), m % 60, q, q
    }'
}

# _weekly_expire_lines: the steps picked in the expiring weekly window (weekly_expire= of the PICK lines, limits.sh);
# nothing when none
_weekly_expire_lines() {
  LC_ALL=C awk '
    $2 == "PICK" { for (i = 5; i <= NF; i++) if ($i ~ /^weekly_expire=/) { n++; if ($i ~ /=step$/) p++; l = l (l == "" ? "" : ", ") $3 " " $4 } }
    END { if (n) printf "- %d step%s in the expiring weekly window (%d past limits.weekly_stop): %s\n", n, (n == 1 ? "" : "s"), p, l }'
}

# _spend_lines <project> <start> <end> <ref>: the project's spend in [start, end) and its sessions; the ledger's 5 h
# and 7 day sums at <ref> (every project, as the limits count them) against the budgets; ACTIVE when a session ran.
# The ledger through _ledger_read (limits.sh): a prune in flight too; a window older than the keep days sees the
# collapsed lines only
_spend_lines() {
  _budgets
  _ledger_read | LC_ALL=C awk -F '\t' -v p="$1" -v s="$2" -v e="$3" -v r="$4" -v b5="$B5" -v b7="$B7" -v n5="$B5_SRC" -v n7="$B7_SRC" '
    $1 !~ /^[0-9]+$/ { next }
    $2 == p && $1 >= s && $1 < e { w += $5; if ($3 != "-") n++ }
    $1 <= r && $1 > r - 18000 { f += $5 }
    $1 <= r && $1 > r - 604800 { d += $5 }
    END {
      printf "- this window: $%.2f in %d session%s\n", w, n, (n == 1 ? "" : "s")
      printf "- last 5 h at the window end: $%.2f of $%s (%s)\n", f, b5, n5
      printf "- last 7 days: $%.2f of $%s (%s)\n", d, b7, n7
      if (n) print "ACTIVE"
    }'
}

report_build() {
  local s=$1 e=$2 now ref s_iso e_iso ticks list="" list_ok=1 key author labels created title updated native line l f q url
  local sec_needs="" sec_deliv="" sec_prog="" sec_fail="" sec_spend="" sec_limits="" sec_next="" waiting=0 act others=0 o c
  local proj tmp head
  now=$(ap_now); ref=$e; [ "$ref" -gt "$now" ] && ref=$now
  proj=$(basename "$(pwd)")
  s_iso=$(ap_date "$s" '%Y-%m-%dT%H:%M:%S'); e_iso=$(ap_date "$e" '%Y-%m-%dT%H:%M:%S')
  head="Regent autopilot · $proj · window $(ap_date "$s" '%Y-%m-%d %H:%M') – $(ap_date "$e" '%Y-%m-%d %H:%M')"
  ticks=$(_ticks_in "$s_iso" "$e_iso")
  list=$(trk list 2>/dev/null) || list_ok=0

  # from the tracker: who waits for a person, what is in flight, what failed
  while IFS="$TAB" read -r key author labels created title updated native <&3; do
    [ -n "$key" ] || continue
    _author_ok "$author" || continue
    if _has "$labels" "$L_NEEDS"; then
      f=$(_wt_report "$key"); q=$(_questions "$f")
      waiting=$((waiting + 1))
      if [ "$q" -gt 0 ]; then l="$q question$([ "$q" = 1 ] || echo s)"; else l="see the last comment on the issue"; fi
      sec_needs="$sec_needs- $(_issue_md "$key" "$title") — needs a person: $l; answer in a comment$([ "$CFG_RESUME" = reply ] && _nh_asks "$f" >/dev/null || printf ', then remove `%s`' "$L_NEEDS")
"
    elif _has "$labels" "$L_SPEC" && ! _has "$labels" "$L_APPROVED"; then
      waiting=$((waiting + 1)); url=$(_mr_url "$key" draft)
      sec_needs="$sec_needs- $(_issue_md "$key" "$title") — Draft proposal to review${url:+: $url}; accept it with \`$L_APPROVED\`
"
    elif _has "$labels" "$L_FAILED"; then
      l=$(_reason "$(_wt_report "$key")")
      sec_fail="$sec_fail- $(_issue_md "$key" "$title") — ${l:-see the last comment on the issue}
"
    elif _has "$labels" "$L_WORKING"; then
      l=$(printf '%s\n' "$ticks" | _last_step "$key")
      q=$(_tasks_of "$key")
      # an issue this host did not pick in the window: what another host last said on it (≤ 10 comments calls)
      o=""
      if [ "$others" -lt 10 ] && ! printf '%s\n' "$ticks" | _ticked "$key"; then
        others=$((others + 1))
        c=$(trk comments "$key" "$EPOCH_ISO" 2>/dev/null) && o=$(host_last "$c")
      fi
      sec_prog="$sec_prog- $(_issue_md "$key" "$title") — ${l:-no step in this window}${q:+ · tasks $q}${o:+ — $o}
"
    fi
  done 3<<EOF
$list
EOF

  # from ticks.log: the deliveries, the errors, the limits
  for key in $(printf '%s\n' "$ticks" | _delivered_keys); do
    title=$(printf '%s\n' "$list" | awk -F '\t' -v k="$key" '$1 == k { print $5; exit }')
    url=$(_mr_url "$key" ready)
    if [ -n "$url" ]; then l="MR: $url"
    else l="branch pushed, no MR link"; tracker_mrs || l="$l ($(tracker_name): open it from the branch)"; fi
    sec_deliv="$sec_deliv- $(_issue_md "$key" "$title") — $l
"
  done
  l=$(printf '%s\n' "$ticks" | awk '$2 == "TICK" && $3 == 2 { n++ } END { print n + 0 }')
  [ "$l" -gt 0 ] && sec_fail="$sec_fail- $l tick$([ "$l" = 1 ] || echo s) ended with a tracker or config error (exit 2) — the ERROR line is in schedule.log
"
  sec_limits=$(printf '%s\n' "$ticks" | _limits_lines "$(ap_date "$ref" '%Y-%m-%dT%H:%M:%S')")

  # the ledger: this project in the window; the budgets at its end (every project, as the limits count them)
  sec_spend=$(_spend_lines "$proj" "$s" "$e" "$ref")

  act=0
  printf '%s\n' "$sec_spend" | grep -qx ACTIVE && act=1
  sec_spend=$(printf '%s\n' "$sec_spend" | grep -vx ACTIVE; printf '%s\n' "$ticks" | _weekly_expire_lines)
  printf '%s\n' "$ticks" | awk '$2 == "TICK" && ($3 == 2 || $3 == 12 || $0 !~ / picked=- /) { f = 1 } END { exit !f }' && act=1

  # the queue and its estimate (select.sh's queue on the same list)
  if [ "$list_ok" = 1 ]; then
    tmp=$(mktemp -d "$(project_dir)/report.XXXXXX") || tmp=""
    if [ -n "$tmp" ]; then
      TICK_TMP=$tmp
      if SELECT_LIST=$list select_queue >/dev/null 2>&1; then
        set -- $(_queue_estimate)
        [ "${1:-0}" -gt 0 ] && sec_next="- $1 issue$([ "$1" = 1 ] || echo s) runnable — est \$$2 to finish (a new issue: its whole cycle; one in flight: the steps it has left)"
      fi
      rm -rf "$tmp"
    fi
    FOREIGN=0
  fi

  if [ "$act" = 0 ]; then
    if [ "$waiting" -gt 0 ]; then echo "$head: no activity · $waiting $([ "$waiting" = 1 ] && echo "issue waits" || echo "issues wait") for you"
    else echo "$head: no activity"; fi
    return 0
  fi
  echo "# $head"
  [ "$list_ok" = 1 ] || printf '\nThe tracker list failed — "Needs you", "In progress", "Failed" and "Next" are left out.\n'
  [ -z "$sec_needs" ] || printf '\n## Needs you\n\n%s' "$sec_needs"
  [ -z "$sec_deliv" ] || printf '\n## Delivered\n\n%s' "$sec_deliv"
  [ -z "$sec_prog" ] || printf '\n## In progress\n\n%s' "$sec_prog"
  [ -z "$sec_fail" ] || printf '\n## Failed\n\n%s' "$sec_fail"
  printf '\n## Spend\n\n%s\n' "$sec_spend"
  [ -z "$sec_limits" ] || printf '\n## Limits\n\n%s\n' "$sec_limits"
  [ -z "$sec_next" ] || printf '\n## Next\n\n%s\n' "$sec_next"
  return 0
}

# --- delivery ----------------------------------------------------------------------------------------------------
# _report_tracker <file>: a comment on the report issue (created once, without the opt-in label)
_report_tracker() {
  local file=$1 f key body
  f=$(_report_issue_file)
  [ -f "$f" ] && read -r key < "$f"
  if [ -z "${key:-}" ]; then
    body="$(project_dir)/report-issue.md"
    printf 'Regent autopilot posts its report here as a comment after each window.\n\nThis issue has no `%s` label: autopilot never works on it.\n' \
      "$CFG_LABEL" > "$body"
    key=$(trk create "$REPORT_TITLE" "$body" "" 2>/dev/null); rm -f "$body"
    [ -n "$key" ] || return 1
    printf '%s\n' "$key" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
    echo "INFO report issue created: $(_issue_ref "$key")"
  fi
  trk comment "$key" "$file" >/dev/null 2>&1 || return 1
  echo "INFO report posted on $(_issue_ref "$key")"
}

# _report_webhook <file>: POST {"text": …} — the URL goes to curl on stdin and is never printed
_report_webhook() {
  local file=$1 url=${REGENT_REPORT_WEBHOOK:-} json status rc u
  [ -n "$url" ] || { echo "WARN report = webhook, but REGENT_REPORT_WEBHOOK is not set (env file)"; return 1; }
  ap_write "the report webhook" || return 1
  json="$(project_dir)/report-webhook.json"
  jq -Rs '{text: .}' "$file" > "$json" || return 1
  u=${url//\\/\\\\}; u=${u//\"/\\\"}
  status=$(printf 'url = "%s"\n' "$u" | curl --silent --max-time 10 -X POST -H 'Content-Type: application/json' \
    --data-binary "@$json" -o /dev/null -w '%{http_code}' --config - 2>/dev/null); rc=$?
  rm -f "$json"
  case "$status" in 2[0-9][0-9]) [ "$rc" = 0 ] && { echo "INFO report sent to the webhook"; return 0; } ;; esac
  echo "WARN the report webhook failed (curl exit $rc, HTTP ${status:-000})"
  return 1
}

# _report_deliver <tracker|webhook> <file>: one delivery of a written report; 1 when it failed (a WARN printed)
_report_deliver() {
  case "$1" in
    tracker) _report_tracker "$2" || { echo "WARN the report was not posted on the tracker"; return 1; } ;;
    webhook) _report_webhook "$2" || return 1 ;;
  esac
  return 0
}

# --- the retry of a failed delivery: <project dir>/report.pending = `<date> <target> <tries> <next epoch>` ----------
REPORT_RETRIES=3
_report_pending_file() { echo "$(project_dir)/report.pending"; }

# _report_pending <date> <target> <tries>: the next try at now + 900 × 4^(tries−1) — 15 min, 1 h, 4 h
_report_pending() {
  local f wait=900 i=1 next
  f=$(_report_pending_file)
  while [ "$i" -lt "$3" ]; do wait=$((wait * 4)); i=$((i + 1)); done
  next=$(( $(ap_now) + wait ))
  printf '%s %s %s %s\n' "$1" "$2" "$3" "$next" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
  echo "INFO the report of $1 is sent again ($2) from $(fmt_time "$next")"
}

# report_drop_pending <date>: the report of a newer window is due — the pending one is given up (its file stays)
report_drop_pending() {
  local f d tgt rest
  f=$(_report_pending_file)
  [ -f "$f" ] || return 0
  read -r d tgt rest < "$f"
  rm -f "$f"
  [ -n "${d:-}" ] || return 0
  echo "WARN the report of $d was not delivered ($tgt) — gave up: the report of $1 is due (the file stays in $AP_HOME/reports)"
  _log_line "REPORT $d $tgt gave up"
}

# report_retry <now>: a pending delivery whose time has come — the stored file again (no rebuild, no `list`); success
# removes report.pending, a failure sets the next try, the third failed retry gives up
report_retry() {
  local f d tgt tries next file
  shadow_on && return 0
  f=$(_report_pending_file)
  [ -f "$f" ] || return 0
  read -r d tgt tries next < "$f"
  case "${tries:-x}${next:-x}" in *[!0-9]*) echo "WARN $f is malformed — removed"; rm -f "$f"; return 0 ;; esac
  case "${tgt:-}" in tracker|webhook) ;; *) echo "WARN $f is malformed — removed"; rm -f "$f"; return 0 ;; esac
  [ "$1" -ge "$next" ] || return 0
  file="$AP_HOME/reports/$(basename "$(pwd)")-$d.md"
  if [ ! -f "$file" ]; then
    rm -f "$f"; echo "WARN the report of $d is gone ($file) — gave up its delivery"; _log_line "REPORT $d $tgt gave up"
    return 0
  fi
  echo "INFO the report of $d: retry $tries of $REPORT_RETRIES ($tgt)"
  if _report_deliver "$tgt" "$file"; then
    rm -f "$f"; _log_line "REPORT $d $tgt retry $tries"; return 0
  fi
  if [ "$tries" -ge "$REPORT_RETRIES" ]; then
    rm -f "$f"
    echo "WARN the report of $d was not delivered ($tgt) — gave up after $REPORT_RETRIES retries; it stays in $file"
    _log_line "REPORT $d $tgt gave up"
    return 0
  fi
  _log_line "REPORT $d $tgt retry $tries failed"
  _report_pending "$d" "$tgt" $((tries + 1))
}

report_run() {
  local d dir file tmp
  d=$(ap_date "$REPORT_START" '%Y-%m-%d')
  dir="$AP_HOME/reports"; file="$dir/$(basename "$(pwd)")-$d.md"
  mkdir -p "$dir" || { echo "WARN cannot create $dir — no report"; return 0; }
  tmp="$file.tmp.$$"
  report_build "$REPORT_START" "$REPORT_END" > "$tmp" && mv "$tmp" "$file"
  printf '%s\n' "$d" > "$(_report_marker).tmp.$$" && mv "$(_report_marker).tmp.$$" "$(_report_marker)"
  echo "INFO morning report: $file"
  case "$CFG_REPORT" in
    tracker|webhook)
      if ! _report_deliver "$CFG_REPORT" "$file"; then
        _log_line "REPORT $d $CFG_REPORT failed"
        _report_pending "$d" "$CFG_REPORT" 1
        return 0
      fi ;;
  esac
  _log_line "REPORT $d $CFG_REPORT"
}

report_cmd() {
  local day="" b
  while [ $# -gt 0 ]; do
    case "$1" in
      --window) day=${2:-}; [ $# -ge 2 ] && shift ;;
      *) echo "ERROR report: unknown argument '$1'"; return 2 ;;
    esac
    shift
  done
  if [ -n "$day" ]; then
    case "$day" in [0-9][0-9][0-9][0-9]-[0-1][0-9]-[0-3][0-9]) ;; *) echo "ERROR --window: '$day' is not YYYY-MM-DD"; return 2 ;; esac
    b=$(_win_of_day "$day") || { echo "INFO no window starts on $day (schedule.days = $CFG_SCHEDULE_DAYS)"; return 0; }
  else
    b=$(_win_last_ended "$(ap_now)") || { echo "INFO no window has ended in the last 8 days"; return 0; }
  fi
  report_build "${b% *}" "${b#* }"
}
