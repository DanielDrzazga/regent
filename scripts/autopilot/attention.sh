#!/usr/bin/env bash
# attention.sh — what waits for a person: the human.tsv snapshot, the headline of a park comment and the
# regent-why:<category> label (docs/autopilot.md#what-waits-for-you).
#
# Sourced by scripts/autopilot.sh (not run on its own), in the project root. A live tick keeps
# <autopilot home>/<project>-<sum>/human.tsv up to date; the dashboard and `status` read it, they never ask the tracker.
#   #regent-human<TAB>1<TAB><at><TAB><qat><TAB><idle>        at: the write · qat: the last queue the tick saw ·
#                                                            idle: 1 when that tick found nothing else to run
#   <kind><TAB><key><TAB><step><TAB><since><TAB><reason><TAB><todo><TAB><url><TAB><title>      one row per issue
# kind: needs-human, failed (labels), approve (a Draft waiting for regent-approved), blocked-unknown (a Blocked by
# line that names no issue, or a cycle) — these four wait for a person and are counted; blocked (waits for another
# issue) and review (an open MR) are informational. A change of archive.parked is read as a row of kind archive (key:
# the change) when it has no issue row. Fields are one line, no tab, at most 160 bytes (attn_clean); empty is `-`.
# The file is written only by a live tick (ATTN_WRITE=1, set after the lock; never in shadow mode, select --print,
# the morning report or a hook): a temporary file in the same directory, then mv.
#
# Writers (no-ops unless ATTN_WRITE=1):
#   attn_list <list TSV>       select_queue: the rows of the labels in the tracker's list — a row whose label is gone
#                              is dropped (idle → 0 when a counted one went), one that is new gets the reason of the
#                              local report (else `-`); carries step, since, reason and todo of a row it knew; removes
#                              the stale regent-why:* labels of an issue that lost regent-needs-human (one label call)
#   attn_outside               the same from the list the gate already read, before a tick ends outside its window
#   attn_prepare <kind> <cat> <report> [reason]   sets ATTN_CAT (the label's category), ATTN_REASON, ATTN_TODO,
#                              ATTN_HEAD (the park comment's headline) and ATTN_WHY (label arguments: +regent-why:<cat>
#                              and -regent-why:<old> for the old ones in PICK_LABELS) for a park
#   attn_park <key> <kind> <step>   after a park's label: its row (since now); a row new to the file sets ATTN_NEW=1 and
#                              calls `notify_park <key> <kind> <step> <reason> <url>` when that function exists
#   attn_end <exit code>       tick_end: qat, idle (1 for exit 10 with nothing picked; 0 for 0, 3, 12; kept for 2, 11)
#                              and the blocked rows from the SKIP lines of the choice
# Readers (pure, take the project's state directory):
#   attn_header <pd>           `at<TAB>qat<TAB>idle` of human.tsv (nothing without a valid file)
#   attn_items <pd>            its rows, then the archive rows of archive.parked
# Categories (regent-why:<cat> on a needs-human park): tools (denied tools) · rule (a park rule) · rework (the rework
# cap) · split (a split proposal) · question (the default: an answer is needed). A triage's questions and an archive
# park carry `question`; their to-do text names the archive.

ATTN_WRITE=${ATTN_WRITE:-0}
ATTN_NEW=0
ATTN_LISTED=""
L_WHY=regent-why

attn_file() { echo "$(project_dir)/human.tsv"; }

# attn_clean <text>: one line — a tab, CR or LF becomes a space, other control characters go, spaces squeezed, cut to
# 160 bytes at a UTF-8 boundary, empty → `-`
attn_clean() {
  printf '%s' "$1" | tr '\t\r\n' '   ' | tr -d '\000-\010\013\014\016-\037\177' | LC_ALL=C awk '
    BEGIN { for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i }
    { s = s (NR > 1 ? " " : "") $0 }
    END {
      gsub(/ +/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s)
      if (length(s) > 160) {
        s = substr(s, 1, 160); n = length(s); i = n; k = 0
        while (i > 1 && k < 3 && ord[substr(s, i, 1)] >= 128 && ord[substr(s, i, 1)] < 192) { i--; k++ }
        c = ord[substr(s, i, 1)]
        need = (c >= 240) ? 4 : (c >= 224) ? 3 : (c >= 192) ? 2 : 1
        if (need > n - i + 1) s = substr(s, 1, i - 1)
        sub(/ $/, "", s)
      }
      print (s == "" ? "-" : s)
    }'
}

# --- the category, the reason and the to-do of a park ---------------------------------------------------------
# attn_cat <report>: tools | rule | question
attn_cat() {
  [ -f "${1:-}" ] || { echo question; return 0; }
  if grep -q 'needed tools outside' "$1" 2>/dev/null; then echo tools
  elif grep -q 'stopped by a park rule' "$1" 2>/dev/null; then echo rule
  else echo question; fi
}

# _attn_first_question <report>: the text of the first numbered item of the NEEDS HUMAN section, else nothing
_attn_first_question() {
  awk '/^#+[ \t]*NEEDS HUMAN/ { on = 1; next }
       on && match($0, /^[ \t]*[0-9]+\.[ \t]+/) { s = substr($0, RLENGTH + 1); gsub(/[*`]/, "", s); print s; exit }' "$1" 2>/dev/null
}

# attn_reason <report>: one line — the first question of a NEEDS HUMAN section, else the first line of the report; a
# park rule's report names the rules that stopped the step
attn_reason() {
  local r rules=""
  [ -f "${1:-}" ] || return 0
  if grep -q 'stopped by a park rule' "$1" 2>/dev/null; then
    grep -q '^\*\*Dependencies\*\*' "$1" && rules="dependencies"
    grep -q '^\*\*Scope\*\*' "$1" && rules="$rules${rules:+, }scope"
    printf '%s' "$(_reason "$1" | sed 's/ *(docs\/autopilot.md#park-rules):*$//')${rules:+ — park rule: $rules}"
    return 0
  fi
  r=$(_attn_first_question "$1")
  [ -n "$r" ] || r=$(_reason "$1")
  printf '%s' "$r"
}

# attn_todo <kind> <cat> [arg]: what the person does
attn_todo() {
  case "$1:$2" in
    needs-human:tools) printf 'add the denied tools to allowed_tools in %s, then remove `%s`' "$CONFIG_FILE" "$L_NEEDS" ;;
    needs-human:rule) printf 'read the findings in the comment: remove `%s` to let the change go on as it is, or revert the commits' "$L_NEEDS" ;;
    needs-human:rework) printf 'raise rework.max_rounds in %s or finish the review yourself, then remove `%s`' "$CONFIG_FILE" "$L_NEEDS" ;;
    needs-human:split) printf 'comment `/regent approve-split` to open the child issues, or answer and remove `%s`' "$L_NEEDS" ;;
    needs-human:archive) printf 'archive it with `/regent:archive %s` on a branch from the base, or fix the cause and remove its line from archive.parked' "${3:-the change}" ;;
    needs-human:*) printf 'answer in a comment on the issue, then remove `%s`' "$L_NEEDS" ;;
    failed:*) printf 'read the last comment and the report, then remove `%s` to try again' "$L_FAILED" ;;
    approve:*) printf 'review the Draft proposal and add `%s` to accept it' "$L_APPROVED" ;;
    blocked-unknown:*) printf 'fix the Blocked by line of the issue (it names an issue that does not exist, itself, or a cycle)' ;;
    blocked:*) printf 'nothing: it waits for the issue it is blocked by' ;;
    review:*) printf 'review and merge the MR, or comment on it for a rework round' ;;
    *) printf 'see the issue' ;;
  esac
}

# attn_prepare <kind> <cat> <report> [reason]: ATTN_* for a park (see the header). cat: tools, rule, rework, split,
# question or archive (labelled question); the reason is the argument, else read from the report
attn_prepare() {
  local kind=$1 cat=$2 report=$3 reason=${4:-} t l
  ATTN_CAT=$cat; [ "$cat" != archive ] || ATTN_CAT=question
  [ -n "$reason" ] || reason=$(attn_reason "$report")
  ATTN_REASON=$(attn_clean "$reason")
  ATTN_TODO=$(attn_clean "$(attn_todo "$kind" "$cat" "${ATTN_ARG:-}")")
  t=${ATTN_REASON%[.:;]}; [ "$t" != - ] || t="a step needs your answer"
  ATTN_HEAD="**Regent autopilot needs you** — $t. **To do:** ${ATTN_TODO%[.]}."
  ATTN_WHY="+$L_WHY:$ATTN_CAT"
  for l in $(printf '%s' "${PICK_LABELS:-}" | tr ',' ' '); do
    case "$l" in "$L_WHY:$ATTN_CAT") ;; "$L_WHY":*) ATTN_WHY="$ATTN_WHY -$l" ;; esac
  done
}

# --- the snapshot -----------------------------------------------------------------------------------------------
# attn_header <pd> / attn_items <pd>: the readers (pure; also for the dashboard and `status`)
attn_header() {
  awk -F '\t' 'NR == 1 && $1 == "#regent-human" && $2 == "1" { printf "%d\t%d\t%d\n", $3 + 0, $4 + 0, $5 + 0 }' "$1/human.tsv" 2>/dev/null
}
attn_items() {
  local pd=$1
  { [ ! -f "$pd/human.tsv" ] || awk -F '\t' 'NR == 1 && $1 == "#regent-human" && $2 == "1" { ok = 1; next } ok && NF >= 8 { print "I\t" $0 }' "$pd/human.tsv"
    [ ! -f "$pd/archive.parked" ] || awk -F '\t' '$1 != "" { printf "A\t%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $4, $5 }' "$pd/archive.parked"
  } | LC_ALL=C awk -F '\t' '
    function cl(s) { gsub(/[\t\r\n]/, " ", s); gsub(/[[:cntrl:]]/, "", s); return (s == "" ? "-" : s) }
    $1 == "I" { n++; row[n] = $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6 "\t" $7 "\t" $8 "\t" $9; keys[$3] = 1; next }
    $1 == "A" { na++; ac[na] = $2; ae[na] = $3; ao[na] = $4; ar[na] = $5; ak[na] = $6 }
    END {
      for (i = 1; i <= n; i++) print row[i]
      for (i = 1; i <= na; i++) {
        if (ak[i] != "" && (ak[i] in keys)) continue
        r = (ar[i] != "" ? cl(ar[i]) : "archive of the change after its merge (" (ao[i] != "" ? cl(ao[i]) : "parked") ")")
        printf "archive\t%s\tarchive\t%d\t%s\tarchive it with /regent:archive %s, or remove its line from archive.parked\t-\t%s\n", cl(ac[i]), ae[i] + 0, r, cl(ac[i]), cl(ac[i])
      }
    }'
}

# attn_rows: the item rows of human.tsv (no header)
attn_rows() {
  awk -F '\t' 'NR == 1 && $1 == "#regent-human" && $2 == "1" { ok = 1; next } ok && NF >= 8' "$(attn_file)" 2>/dev/null
}

# attn_store <qat|-> <idle|->: stdin = the item rows → human.tsv; - keeps the file's value (0 without one)
attn_store() {
  local f hdr oq=0 oi=0 q=$1 i=$2 tmp
  f=$(attn_file)
  hdr=$(attn_header "$(project_dir)")
  if [ -n "$hdr" ]; then oq=$(printf '%s' "$hdr" | cut -f2); oi=$(printf '%s' "$hdr" | cut -f3); fi
  [ "$q" != - ] || q=$oq
  [ "$i" != - ] || i=$oi
  mkdir -p "$(dirname "$f")" 2>/dev/null || return 0
  tmp="$f.tmp.$$"
  { printf '#regent-human\t1\t%s\t%s\t%s\n' "$(ap_now)" "$q" "$i"; cat; } > "$tmp" && mv -f "$tmp" "$f"
}

# _attn_row <kind> <key> <step> <since> <reason> <todo> <url> <title>: one cleaned row
_attn_row() {
  local u
  u=$(printf '%s' "$7" | tr -d '\t\r\n')
  case "$u" in https://*) ;; *) u=- ;; esac
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$(attn_clean "$2")" "$(attn_clean "$3")" "$4" "$(attn_clean "$5")" \
    "$(attn_clean "$6")" "$u" "$(attn_clean "$8")"
}

# _attn_old <kind> <key>: step, since, reason, todo of the row the file has (nothing without one)
_attn_old() {
  attn_rows | awk -F '\t' -v k="$1" -v key="$2" '$1 == k && $2 == key { print $3 "\t" $4 "\t" $5 "\t" $6; exit }'
}

_attn_live() {
  [ "$ATTN_WRITE" = 1 ] || return 1
  _print_pure && return 1
  shadow_on && return 1
  return 0
}

# --- the archive MR in review -----------------------------------------------------------------------------------
# attn_archive_mr <change> <url|->: the archive MR was opened (archive = mr) — an informational row until it is merged
# or closed; the runner knows the url from opening it, so no tracker call is needed to show it
attn_archive_mr() {
  local c=$1 url=${2:--} now old since
  _attn_live || return 0
  now=$(ap_now)
  old=$(_attn_old archive-review "$c"); since=$(printf '%s' "$old" | cut -f2); [ -n "$since" ] || since=$now
  { attn_rows | awk -F '\t' -v key="$c" '!($1 == "archive-review" && $2 == key)'
    _attn_row archive-review "$c" archive "$since" "the archive MR is open" "review and merge the archive MR" "$url" "docs: archive $c"
  } | attn_store - -
}

# _attn_archive_keep: stdin rows → stdout; an archive-review row goes when the archive is merged or the MR closed, as far
# as the refs of the last fetch say (no network): the change is gone from <SDD directory>/changes/ on the base, or the
# <prefix><change>-archive branch is gone from origin. An unknown base keeps the row.
_attn_archive_keep() {
  local line kind key base
  base=${CFG_BASE_BRANCH:-$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)}; base=${base#origin/}   # local refs only
  while IFS= read -r line; do
    kind=${line%%"$TAB"*}
    if [ "$kind" = archive-review ] && [ -n "$base" ]; then
      key=${line#*"$TAB"}; key=${key%%"$TAB"*}
      git rev-parse -q --verify "origin/$base" >/dev/null 2>&1 || { printf '%s\n' "$line"; continue; }
      git cat-file -e "origin/$base:$SD/changes/$key/proposal.md" 2>/dev/null || continue
      git show-ref -q --verify "refs/remotes/origin/$CFG_BRANCH_PREFIX$key-archive" || continue
    fi
    printf '%s\n' "$line"
  done
}

# attn_list <list TSV>
attn_list() {
  local list=$1 key author labels created title updated native kind old step since reason todo url l why gone=0 now ok
  _attn_live || return 0
  [ -z "${SELECT_LIST+x}" ] || return 0
  now=$(ap_now); ok="$TICK_TMP/human.new"; : > "$ok"; : > "$TICK_TMP/human.keys"
  while IFS="$TAB" read -r key author labels created title updated native; do
    [ -n "$key" ] || continue
    if ! _author_ok "$author" && ! split_child "$key" "$author"; then continue; fi
    printf '%s\n' "$key" >> "$TICK_TMP/human.keys"
    # regent-why:* without regent-needs-human: a person answered — the category is stale
    why=""
    for l in $(printf '%s' "$labels" | tr ',' ' '); do case "$l" in "$L_WHY":*) why="$why -$l" ;; esac; done
    if [ -n "$why" ] && ! _has "$labels" "$L_NEEDS" && ! _print_on; then
      # shellcheck disable=SC2086
      trk label "$key" $why >/dev/null 2>&1 || echo "WARN  could not remove the stale $L_WHY label of $key"
    fi
    kind=""
    if _has "$labels" "$L_FAILED"; then kind=failed
    elif _has "$labels" "$L_NEEDS"; then kind=needs-human
    elif _has "$labels" "$L_REVIEW"; then kind=review
    elif _has "$labels" "$L_SPEC" && ! _has "$labels" "$L_APPROVED"; then kind=approve
    fi
    [ -n "$kind" ] || continue
    old=$(_attn_old "$kind" "$key")
    if [ -n "$old" ]; then
      IFS="$TAB" read -r step since reason todo <<EOF
$old
EOF
    else
      step=-; since=$now
      reason=-; [ "$kind" != needs-human ] && [ "$kind" != failed ] || reason=$(attn_clean "$(attn_reason "$(_wt_report "$key" 2>/dev/null)")")
      todo=$(attn_todo "$kind" question)
    fi
    url=$(_issue_link "$key" 2>/dev/null)
    _attn_row "$kind" "$key" "$step" "$since" "$reason" "$todo" "$url" "$title" >> "$ok"
  done <<EOF
$list
EOF
  # a counted row whose label is gone: someone answered — the next tick may find work
  while IFS="$TAB" read -r kind key _; do
    case "$kind" in needs-human|failed|approve) ;; *) continue ;; esac
    awk -F '\t' -v k="$kind" -v key="$key" '$1 == k && $2 == key { f = 1 } END { exit !f }' "$ok" || gone=1
  done <<EOF
$(attn_rows)
EOF
  # blocked rows stay until the choice of this tick (attn_end) rebuilds them — only for issues still listed
  attn_rows | awk -F '\t' -v kf="$TICK_TMP/human.keys" 'BEGIN { while ((getline l < kf) > 0) keep[l] = 1 }
    ($1 == "blocked" || $1 == "blocked-unknown") && ($2 in keep)' >> "$ok"
  attn_rows | awk -F '\t' '$1 == "archive-review"' | _attn_archive_keep >> "$ok"
  ATTN_LISTED=1
  attn_store - "$([ "$gone" = 1 ] && echo 0 || echo -)" < "$ok"
}

# attn_outside: before a tick ends outside its window — the list the gate read (commands.sh), no extra call
attn_outside() {
  _attn_live || return 0
  [ -f "$TICK_TMP/list" ] || return 0
  cp "$TICK_TMP/list" "$TICK_TMP/list.queue" 2>/dev/null
  attn_list "$(cat "$TICK_TMP/list")"
}

# attn_park <key> <kind> <step>: after the park's label (attn_prepare first)
attn_park() {
  local key=$1 kind=$2 step=$3 now url new=0 title
  _attn_live || return 0
  now=$(ap_now)
  attn_rows | awk -F '\t' -v k="$kind" -v key="$key" '$1 == k && $2 == key { f = 1 } END { exit !f }' || new=1
  title=${PICK_TITLE:-$(awk -F '\t' -v k="$key" '$1 == k { print $5; exit }' "$TICK_TMP/list.queue" 2>/dev/null)}
  url=$(_issue_link "$key" 2>/dev/null)
  { attn_rows | awk -F '\t' -v key="$key" '$2 != key'
    _attn_row "$kind" "$key" "$step" "$now" "${ATTN_REASON:--}" "${ATTN_TODO:--}" "$url" "${title:--}"
  } | attn_store - 0
  if [ "$new" = 1 ]; then
    ATTN_NEW=1
    if declare -F notify_park >/dev/null 2>&1; then notify_park "$key" "$kind" "$step" "${ATTN_REASON:--}" "${url:--}" || true; fi
  fi
  return 0
}

# attn_end <exit code>: from tick_end — qat now when the queue was read, idle by the exit code, the blocked rows
attn_end() {
  local code=$1 idle=- sel tmp line key kind reason old since title
  _attn_live && [ -d "${TICK_TMP:-}" ] || return 0
  sel="$TICK_TMP/select.out"; [ -f "$sel" ] || sel="$TICK_TMP/select.print"
  case "$code" in
    10) if [ "${TICK_KEY:--}" = - ]; then idle=1; else idle=0; fi ;;
    0|3|12) idle=0 ;;
  esac
  # no queue read by this tick (the gate ended it): nothing to say
  if [ -z "${ATTN_LISTED:-}" ]; then case "$code" in 0|3|10|12) ;; *) return 0 ;; esac; fi
  tmp="$TICK_TMP/human.end"
  attn_rows | _attn_archive_keep > "$tmp"
  if [ -f "$sel" ]; then
    # the choice ran: its SKIP lines replace the blocked rows
    awk -F '\t' '$1 != "blocked" && $1 != "blocked-unknown"' "$tmp" > "$tmp.rows"
    awk '$1 == "SKIP" && $3 ~ /^blocked/' "$sel" > "$tmp.skips"
    while IFS= read -r line; do
      key=$(printf '%s' "$line" | awk '{ print $2 }')
      case "$line" in "SKIP $key blocked-unknown"*) kind=blocked-unknown ;; *) kind=blocked ;; esac
      reason=${line#"SKIP $key "}
      case "$line" in *"("*")"*) reason="$kind: ${line#*(}"; reason=${reason%)*} ;; esac
      old=$(_attn_old "$kind" "$key")
      since=$(printf '%s' "$old" | cut -f2); [ -n "$since" ] || since=$(ap_now)
      title=$(awk -F '\t' -v k="$key" '$1 == k { print $5; exit }' "$TICK_TMP/list.queue" 2>/dev/null)
      _attn_row "$kind" "$key" - "$since" "$reason" "$(attn_todo "$kind" -)" "$(_issue_link "$key" 2>/dev/null)" "${title:--}" >> "$tmp.rows"
    done < "$tmp.skips"
    mv -f "$tmp.rows" "$tmp"
  fi
  attn_store "$(ap_now)" "$idle" < "$tmp"
}

# attn_why_off <labels(comma)>: `-regent-why:<cat>` arguments for the category labels among them — where the runner
# itself removes regent-needs-human (/regent retry, abandon, a split)
attn_why_off() {
  local l
  for l in $(printf '%s' "$1" | tr ',' ' '); do
    case "$l" in "$L_WHY":*) printf '%s\n' "-$l" ;; esac
  done
}
