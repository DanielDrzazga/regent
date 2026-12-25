#!/usr/bin/env bash
# commands.sh — control autopilot from the tracker: `/regent …` commands in issue comments
# (docs/autopilot.md#controlling-autopilot-from-the-tracker).
#
# Sourced by scripts/autopilot.sh after select.sh (not run on its own); `tick` calls commands_run under the lock,
# before the kill switch and the window checks (so `/regent resume` works while the kill switch is set) and before
# the choice of work. Run in the project root. Every tracker call goes through trk (select.sh).
#
# A command is a comment on an issue carrying the opt-in label whose whole first line, trimmed, is exactly one of:
#   /regent status    reply: the next step, the attempts, the spend, the branch, what the issue waits for
#   /regent accept    take every recommendation of the question the issue is parked with: remove regent-needs-human and
#                     regent-why:*; the next session reads the accepted questions in answers.md (select.sh _answers).
#                     Refused with a reply when the park is no question or a question has no `recommended:`
#   /regent retry     remove regent-failed and regent-needs-human, reset the attempts in the worktree
#   /regent approve   add regent-approved
#   /regent spec      add regent-spec, remove regent-auto (the per-issue autonomy labels)
#   /regent auto      add regent-auto, remove regent-spec
#   /regent stop      set the kill switch (as `autopilot.sh stop`)
#   /regent resume    remove the kill switch (as `autopilot.sh resume`)
#   /regent abandon   remove the worktree (kept when it has uncommitted changes; the branch stays), remove the
#                     runner's labels, regent-approved and the opt-in label
#   /regent approve-split   on an issue parked with a split proposal (regent-needs-human, .autopilot/split.tsv in this
#                     host's worktree): create the child issues (queue.sh split_create) — the issue becomes an epic
# by an author in allowed_authors (an empty list admits everyone only on Trello). Every command gets a reply comment
# starting `Regent autopilot: \`/regent <command>\``; a foreign author's command, an unknown `/regent …` line, a
# command inside a longer first line and autopilot's own comments are ignored without a reply.
# Several hosts on one tracker: a host-local command (stop, resume; retry, abandon, approve-split and status when this
# host has the issue's worktree) always acts and replies. Any other one (approve, spec, auto; retry, abandon,
# approve-split and status without a worktree here) first re-reads `comments <key> <the command's created>`: when
# another host's reply to it exists, no label call, no reply — `INFO command /regent <c> on <key>: answered by another
# host`. /regent status without a worktree here adds what another host last said on the issue (select.sh host_last).
#
# Cost: the tracker's `list` (reused by the choice of work when no command changed a label), then `comments` only
# for an issue whose `updated` column changed since the last tick, and one more per issue-level command (the re-read).
# Cursor: <autopilot home>/cursor/<project>/<key> holds the time of the last comment taken; <key>.updated the
# issue's `updated` at that time. Without a cursor the comments after the newest reply to a command count (a lost
# cursor does not replay commands already answered).
#
# Functions:
#   commands_run       the whole pass; 0 done (or commands = off, or shadow mode: nothing is read or written),
#                      2 a tracker error. CMD_CHANGED=1 when a command changed the tracker or the kill switch;
#                      otherwise the list is left in $TICK_TMP/list for select_queue
#   resume_run         resume = reply: an allowed author's comment newer than the question an issue is parked with
#                      (regent-why:question) removes regent-needs-human — no command needed, also with commands = off.
#                      Called after the window check; 0 done, 2 a tracker error. Reads the comments of a parked issue
#                      only when its `updated` moved (<cursor dir>/<key>.resume)
#   command_apply <key> <labels> <author> <command> [title] [created]  one command's effect and its reply (with
#                      <created>: skipped when it is issue-level and another host answered it)
# Environment: CFG_COMMANDS, CFG_RESUME (config.sh); TICK_TMP (autopilot.sh); STOP_FILE, AP_HOME.

CMD_NAMES="status accept retry approve spec auto stop resume abandon approve-split"
L_SPEC_ONLY=regent-spec; L_AUTO=regent-auto

# _cmd_dir: the cursor directory of this project
_cmd_dir() { echo "$AP_HOME/cursor/$(basename "$(project_dir)")"; }

# _cmd_scan <since-is-known 0|1>: the comments TSV on stdin → `CMD <TAB> author <TAB> created <TAB> command` per
# command-shaped comment, then `LAST <TAB> created` of the newest comment taken into account. Without a cursor the
# comments up to the newest reply to a command are left out
_cmd_scan() {
  awk -F '\t' -v known="$1" -v names=" $CMD_NAMES " '
    function first(s,   o, i, c, n) {
      o = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\" && i < n) { i++; c = substr(s, i, 1); if (c == "n") break; o = o (c == "t" ? "\t" : c) }
        else o = o c
      }
      gsub(/\r/, "", o); sub(/^[ \t]+/, "", o); sub(/[ \t]+$/, "", o)
      return o
    }
    NF >= 3 { n++; a[n] = $1; t[n] = $2; b[n] = $3; if (!known && $3 ~ /^Regent autopilot: `\/regent /) from = n }
    END {
      for (i = from + 1; i <= n; i++) {
        l = first(b[i])
        if (l ~ /^\/regent [a-z-]+$/ && index(names, " " substr(l, 9) " ")) printf "CMD\t%s\t%s\t%s\n", a[i], t[i], substr(l, 9)
      }
      if (n) printf "LAST\t%s\n", t[n]
    }'
}

# _cmd_reply <key> <command> <author> <text>
_cmd_reply() { _post "$1" "Regent autopilot: \`/regent $2\` ($3) — $4"; }

# _cmd_needs <labels>: what a parked issue waits for
_cmd_needs() {
  if [ "$CFG_RESUME" = reply ] && _has "$1" "$L_WHY:question"; then echo "answer the question in a comment (another kind of stop: remove $L_NEEDS)"
  else echo "answer the question in a comment, then remove $L_NEEDS"; fi
}

# _cmd_status <key> <labels>: the reply text of /regent status
_cmd_status() {
  local key=$1 labels=$2 change approved=0 att=0 waits other
  if _has "$labels" "$L_SKIP"; then waits="a person: remove $L_SKIP"
  elif _has "$labels" "$L_EPIC"; then waits="nothing: an epic — its child issues carry the work"
  elif _has "$labels" "$L_NEEDS"; then waits="a person: $(_cmd_needs "$labels")"
  elif _has "$labels" "$L_FAILED"; then waits="a person: remove $L_FAILED (or /regent retry)"
  elif _has "$labels" "$L_REVIEW" && _has "$labels" "$L_REWORK"; then waits="a rework round of the MR's review comments ($L_REWORK)"
  elif _has "$labels" "$L_REVIEW"; then waits="the review of the MR — autopilot is done"
  elif _has "$labels" "$L_SPEC" && ! _has "$labels" "$L_APPROVED"; then waits="$L_APPROVED (or /regent approve) on the Draft proposal"
  elif _has "$labels" "$L_WORKING"; then waits="the next tick"
  else waits="its turn in the queue"; fi
  [ -e "$STOP_FILE" ] && waits="$waits; the kill switch is set (/regent resume)"
  _has "$labels" "$L_APPROVED" && approved=1
  change=$(_wt_change "$key")
  if [ -n "$change" ]; then
    worktree_path "$change"
    next_step "$change" "$approved" >/dev/null
    att=$(_attempts_get "$NEXT")
    printf 'status on %s\n\n- next step: %s (%s)\n- attempts: %s of %s\n- spend: ≈ $%s\n- branch: `%s`\n- waits for: %s\n' \
      "$AP_HOST" "$NEXT" "$NEXT_REASON" "$att" "$CFG_ATTEMPTS_MAX" "$(_task_spent "$key")" "$BRANCH" "$waits"
  else
    printf 'status on %s\n\n- next step: none here — no worktree on this host\n- spend: ≈ $%s\n- waits for: %s\n' \
      "$AP_HOST" "$(_task_spent "$key")" "$waits"
    # what another host last said on the issue (select.sh host_last)
    other=$(host_last "$(trk comments "$key" "$EPOCH_ISO" 2>/dev/null)")
    [ -z "$other" ] || printf -- '- last tick elsewhere: %s\n' "$other"
  fi
}

# _cmd_abandon <key>: the worktree goes (its .autopilot/ kept under done/), unless it has uncommitted changes;
# prints what happened
_cmd_abandon() {
  local change keep
  change=$(_wt_change "$1")
  if [ -z "$change" ]; then echo "no worktree on this host"; return 0; fi
  worktree_path "$change"
  if [ -n "$(git -C "$WT" status --porcelain 2>/dev/null)" ]; then
    echo "the worktree $WT has uncommitted changes — kept for a person"; return 0
  fi
  keep="$(project_dir)/done/$(basename "$WT")-$(ap_now)"
  mkdir -p "$(dirname "$keep")" && mv "$WT/.autopilot" "$keep" 2>/dev/null
  if git worktree remove --force "$WT" < /dev/null 2>/dev/null; then echo "worktree removed (logs in $keep)"
  else echo "the worktree $WT could not be removed"; fi
}

# _cmd_split <key> <labels> <title>: /regent approve-split — the split of this host's worktree, or why not
_cmd_split() {
  local change rc
  if ! _has "$2" "$L_NEEDS"; then echo "nothing to split: the issue is not parked with a split proposal"; return 0; fi
  change=$(_wt_change "$1")
  [ -n "$change" ] && worktree_path "$change"
  if [ -z "$change" ] || [ ! -s "$WT/.autopilot/split.tsv" ]; then echo "no split proposal on $AP_HOST"; return 0; fi
  split_create "$1" "$2" "$3" >&2; rc=$?
  [ "$rc" -eq 0 ] || return 2
  echo "split into $SPLIT_KEYS — this issue is an epic now ($L_EPIC)"
}

# _why_other <labels>: the category of a regent-why label that is no question (tools, rule, rework, split), else nothing
_why_other() {
  local l _al
  IFS=, read -ra _al <<< "$1"
  for l in "${_al[@]}"; do case "$l" in "$L_WHY":question) ;; "$L_WHY":*) echo "${l#"$L_WHY":}"; return 0 ;; esac; done
}

# _nh_state <key> [until]: the question the issue is parked with, from its comments (those up to <until>): one line
# <questions> <TAB> <first without a recommendation> <TAB> <author of the newest answer after it> <TAB> <resumed 0|1> —
# nothing without a question; 2 on a tracker error. An answer: a comment of an allowed author, no command, not the runner's
_nh_state() {
  local c me
  c=$(trk comments "$1" "$EPOCH_ISO") || return 2
  me=$(_whoami) || return 2
  _nh_env "$me"
  printf '%s\n' "$c" | awk -F '\t' -v until="${2:-}" "$NH_AWK"'
    NF >= 3 && (until == "" || $2 <= until) {
      if (nh_park($3)) { if (nh_trusted($1)) { q = $3; who = ""; done = 0 } next }
      if (q == "") next
      if ($3 ~ /^Regent autopilot: answer of / && nh_trusted($1)) { done = 1; next }
      if (nh_own($3) || nh_command($3) || !nh_allowed($1)) next
      who = $1; done = 0
    }
    END { if (q != "" && nh_read(nh_unesc(q))) printf "%d\t%d\t%s\t%d\n", NH_N, NH_BAD, who, done }'
}

# _cmd_accept <key> <labels> <created>: the reply of /regent accept; 0 accepted (the labels are the caller's), 1 refused,
# 2 a tracker error
_cmd_accept() {
  local st n bad other
  if ! _has "$2" "$L_NEEDS"; then echo "nothing to accept: the issue does not wait for an answer."; return 1; fi
  other=$(_why_other "$2")
  if [ -n "$other" ]; then echo "nothing to accept: the issue is not parked with a question ($L_WHY:$other). To do: $(attn_todo needs-human "$other")."; return 1; fi
  st=$(_nh_state "$1" "$3") || return 2
  if [ -z "$st" ]; then echo "nothing to accept: the last stop asks no numbered question. Read its comment, then remove \`$L_NEEDS\`."; return 1; fi
  n=$(printf '%s' "$st" | cut -f1); bad=$(printf '%s' "$st" | cut -f2)
  if [ "$bad" != 0 ]; then echo "not accepted: question $bad has no \`recommended:\`. Answer in a comment, then remove \`$L_NEEDS\`."; return 1; fi
  echo "$n recommendation$([ "$n" = 1 ] || echo s) accepted, $L_NEEDS removed — the issue is back in the queue."
}

# _cmd_local <command> <key>: 0 when the command acts on this host alone — stop and resume (its kill switch); retry,
# abandon, approve-split and status when this host has the issue's worktree
_cmd_local() {
  case "$1" in
    stop|resume) return 0 ;;
    retry|abandon|approve-split|status) [ -n "$(_wt_change "$2")" ] ;;
    *) return 1 ;;
  esac
}

# _cmd_answered <key> <command> <created>: 0 when a reply to `/regent <command>` newer than <created> exists (another
# host answered it); 1 none; 2 a tracker error
_cmd_answered() {
  local c
  c=$(trk comments "$1" "$3") || return 2
  printf '%s\n' "$c" | awk -F '\t' -v p="Regent autopilot: \`/regent $2\`" 'index($3, p) == 1 { f = 1 } END { exit !f }'
}

command_apply() {
  local key=$1 labels=$2 author=$3 cmd=$4 title=${5:-} created=${6:-} text change rc
  # an issue-level command another host answered already: no label call, no reply (the cursor still moves)
  if [ -n "$created" ] && ! _cmd_local "$cmd" "$key"; then
    _cmd_answered "$key" "$cmd" "$created"; rc=$?
    case "$rc" in
      0) echo "INFO command /regent $cmd on $key: answered by another host"; return 0 ;;
      2) echo "ERROR tracker comments failed for $key — no work this tick"; return 2 ;;
    esac
  fi
  case "$cmd" in
    status)
      text=$(_cmd_status "$key" "$labels") ;;
    accept)
      text=$(_cmd_accept "$key" "$labels" "$created"); rc=$?
      case "$rc" in
        0) # shellcheck disable=SC2046
           trk label "$key" "-$L_NEEDS" $(attn_why_off "$labels") || return 2
           CMD_CHANGED=1 ;;
        2) echo "ERROR tracker comments failed for $key — no work this tick"; return 2 ;;
      esac ;;
    retry)
      # shellcheck disable=SC2046
      trk label "$key" "-$L_FAILED" "-$L_NEEDS" $(attn_why_off "$labels") || return 2
      change=$(_wt_change "$key")
      if [ -n "$change" ]; then worktree_path "$change"; rm -f "$WT/.autopilot/attempts"; fi
      CMD_CHANGED=1
      text="$L_FAILED and $L_NEEDS removed, the attempts reset — the issue is back in the queue." ;;
    approve)
      trk label "$key" "+$L_APPROVED" || return 2
      CMD_CHANGED=1
      text="$L_APPROVED added." ;;
    spec|auto)
      if [ "$cmd" = spec ]; then trk label "$key" "+$L_SPEC_ONLY" "-$L_AUTO" || return 2
      else trk label "$key" "+$L_AUTO" "-$L_SPEC_ONLY" || return 2; fi
      CMD_CHANGED=1
      text="regent-$cmd set for this issue." ;;
    stop)
      mkdir -p "$AP_HOME" && write_file "$STOP_FILE" "stopped $(fmt_time "$(ap_now)") by /regent stop on issue $key ($author)"
      CMD_CHANGED=1
      text="kill switch set on $AP_HOST — every tick exits 11 until \`/regent resume\` or \`autopilot.sh resume\`." ;;
    resume)
      if [ -e "$STOP_FILE" ]; then rm -f "$STOP_FILE"; text="kill switch removed on $AP_HOST."
      else text="the kill switch on $AP_HOST was not set."; fi
      CMD_CHANGED=1 ;;
    abandon)
      text=$(_cmd_abandon "$key")
      trk label "$key" "-$CFG_LABEL" "-$L_WORKING" "-$L_NEEDS" "-$L_SPEC" "-$L_APPROVED" "-$L_REVIEW" "-$L_REWORK" "-$L_FAILED" "-$L_EPIC" $(attn_why_off "$labels") || return 2
      CMD_CHANGED=1
      text="abandoned: $text; the labels and the opt-in label \`$CFG_LABEL\` removed, the branch stays." ;;
    approve-split)
      text=$(_cmd_split "$key" "$labels" "$title") || return 2
      CMD_CHANGED=1 ;;
    *) return 0 ;;
  esac
  echo "INFO command /regent $cmd on $key by $author"
  _cmd_reply "$key" "$cmd" "$author" "$text" || return 2
}

commands_run() {
  local list dir key author labels created title updated native since known comments line kind a t c last rc
  CMD_CHANGED=0
  [ "$CFG_COMMANDS" = on ] || return 0
  if shadow_on; then echo "INFO commands skipped (shadow mode)"; return 0; fi
  list=$(trk list) || { echo "ERROR tracker list failed — no work this tick"; return 2; }
  dir=$(_cmd_dir); mkdir -p "$dir" || return 2
  while IFS="$TAB" read -r key author labels created title updated native <&3; do
    [ -n "$key" ] || continue
    # unchanged since the last look: no comments call
    [ -n "$updated" ] && [ "$(cat "$dir/$key.updated" 2>/dev/null)" = "$updated" ] && continue
    if [ -s "$dir/$key" ]; then since=$(cat "$dir/$key"); known=1; else since=$EPOCH_ISO; known=0; fi
    comments=$(trk comments "$key" "$since") || { echo "ERROR tracker comments failed for $key — no work this tick"; return 2; }
    last=""
    while IFS="$TAB" read -r kind a t c; do
      case "$kind" in
        CMD) if _author_ok "$a"; then
               command_apply "$key" "$labels" "$a" "$c" "$title" "$t" < /dev/null; rc=$?
               [ "$rc" -eq 0 ] || return "$rc"
             fi
             # the cursor moves with every command taken, so a failure later does not repeat it
             printf '%s\n' "$t" > "$dir/$key.tmp" && mv "$dir/$key.tmp" "$dir/$key" ;;
        LAST) last=$a ;;
      esac
    done <<EOF
$(printf '%s\n' "$comments" | _cmd_scan "$known")
EOF
    [ -z "$last" ] || { printf '%s\n' "$last" > "$dir/$key.tmp" && mv "$dir/$key.tmp" "$dir/$key"; }
    printf '%s\n' "$updated" > "$dir/$key.updated.tmp" && mv "$dir/$key.updated.tmp" "$dir/$key.updated"
  done 3<<EOF
$list
EOF
  [ "$CMD_CHANGED" = 1 ] || printf '%s\n' "$list" > "$TICK_TMP/list"
  return 0
}

resume_run() {
  local list dir key author labels created title updated native st who changed=0
  [ "$CFG_RESUME" = reply ] || return 0
  shadow_on && return 0
  if [ -f "$TICK_TMP/list" ]; then list=$(cat "$TICK_TMP/list")
  else list=$(trk list) || { echo "ERROR tracker list failed — no work this tick"; return 2; }; fi
  dir=$(_cmd_dir); mkdir -p "$dir" || return 2
  while IFS="$TAB" read -r key author labels created title updated native <&3; do
    [ -n "$key" ] || continue
    _has "$labels" "$L_NEEDS" && _has "$labels" "$L_WHY:question" && [ -z "$(_why_other "$labels")" ] || continue
    [ -n "$updated" ] && [ "$(cat "$dir/$key.resume" 2>/dev/null)" = "$updated" ] && continue
    st=$(_nh_state "$key") || { echo "ERROR tracker comments failed for $key — no work this tick"; return 2; }
    who=$(printf '%s' "$st" | cut -f3)
    # answered and read before, the label is back: a person holds the issue
    if [ -n "$who" ] && [ "$(printf '%s' "$st" | cut -f4)" = 0 ]; then
      # shellcheck disable=SC2046
      trk label "$key" "-$L_NEEDS" $(attn_why_off "$labels") || return 2
      changed=1
      echo "INFO answer of $who on $key: $L_NEEDS removed (resume = reply)"
      _post "$key" "Regent autopilot: answer of $who read — $L_NEEDS removed, the issue is back in the queue." || return 2
    fi
    printf '%s\n' "$updated" > "$dir/$key.resume.tmp" && mv "$dir/$key.resume.tmp" "$dir/$key.resume"
  done 3<<EOF
$list
EOF
  # the choice of work reads the list again: the labels moved
  [ "$changed" = 0 ] || rm -f "$TICK_TMP/list"
  return 0
}
