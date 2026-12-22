#!/usr/bin/env bash
# queue.sh — shaping the autopilot queue: issues blocked by other issues (docs/autopilot.md#dependencies-between-issues),
# the split of an issue above its size ceiling (#large-issues), the chores of an empty queue (#idle-chores).
#
# Sourced by scripts/autopilot.sh after select.sh (not run on its own); select_queue calls blk_filter, step.sh
# split_check, select_act _split_act, commands.sh split_create, select_next chore_pick, select_run chore_run_pick. Run
# in the project root. Every tracker call goes through trk (select.sh): show and state are reading verbs, so the blocked-by
# check runs in shadow mode too.
#
# Functions:
#   blk_parse                    stdin: an issue as `show` prints it (title, blank line, body) → the keys its
#                                `Blocked by:` / `Depends on:` lines name (case-insensitive; a leading `-`, `*`, `>` or
#                                `**` is allowed), one per line, normalized for CFG_TRACKER: `#12`, `12`, `GROUP-12` (→ 12)
#                                and a URL (its last path segment; Trello: the short link after /c/) on GitHub and
#                                GitLab; on Trello a short link (8 letters or digits) or a card URL; on Jira an issue key in
#                                any case (upper-cased: proj-7 → PROJ-7) or a URL …/browse/<KEY> (#12 and a bare number
#                                are not Jira keys). The list is comma or
#                                space separated; the first word that is not a key ends it (the text after the list)
#   blk_keys <key> <updated>     the issue's blocker keys: read with `show` and kept in <project dir>/blockers/<key> with
#                                the `updated` time of `list` — read again only when it changed (or is empty); 1 when
#                                show failed
#   blk_filter                   $QUEUE.raw without the issues that are blocked (select_queue, before the sort): every
#                                listed key must be closed — open in the list, else `state <key>` once per tick
#                                ($TICK_TMP/state). Prints `SKIP <key> blocked by <keys>` (an open blocker),
#                                `SKIP <key> blocked-unknown (…)` (a blocker that does not exist, the issue's own key, a
#                                cycle of Blocked by lines among the listed issues), `SKIP <key> blocked (…)` (a show or
#                                state call failed: the issue waits). An issue in regent-review is not checked, nor
#                                the morning report's queue (SELECT_LIST: no API call beyond its list)
#   split_parse / split_check / split_create / split_child / _split_act
#                                the SPLIT PROPOSAL of a propose session → .autopilot/split.tsv; the child issues (each
#                                Blocked by the one before), the parent's regent-epic; a child admitted by its key
#                                (split.children) or, on any host, by the bot author, its marker line and its epic parent
#   chore_pick / chore_run_pick  the idle chores (idle.chores, idle.every_days): stale (chore_stale — sdd-check.sh stale,
#                                one regent-chore issue) and dependency-update (chore_deps — a session, deps_green, an MR);
#                                a chore's estimate × LIMITS_FIT (limits.sh) must fit; its PICK line ends ` expire=` and
#                                ` model=` / ` effort=` (dependency-update: model / effort only) as select_next's
#   deps_green <stream-json>     0 when the session's last `make check` followed its last `git commit` and passed
# Environment: CFG_TRACKER (config.sh); QUEUE, TICK_TMP, TAB (select.sh, autopilot.sh); $TICK_TMP/updated (key <TAB>
#   updated) and $TICK_TMP/open.keys, written by select_queue.

# --- blocked-by --------------------------------------------------------------------------------------------------
blk_parse() {
  awk -v trk="$CFG_TRACKER" '
    function norm(t,   n, a) {
      sub(/^[<(]+/, "", t); sub(/[>).;:]+$/, "", t)
      if (trk == "jira") {
        if (t ~ /^[Hh][Tt][Tt][Pp][Ss]?:\/\//) {
          sub(/[?#].*$/, "", t); sub(/\/+$/, "", t)
          if (!match(t, /\/browse\/[A-Za-z][A-Za-z0-9_]*-[0-9]+$/)) return ""
          t = substr(t, RSTART + 8)
        }
        return (t ~ /^[A-Za-z][A-Za-z0-9_]*-[1-9][0-9]*$/) ? toupper(t) : ""
      }
      if (t ~ /^[Hh][Tt][Tt][Pp][Ss]?:\/\//) {
        sub(/[?#].*$/, "", t); sub(/\/+$/, "", t)
        if (trk == "trello" && match(t, /\/c\/[A-Za-z0-9]+/)) return substr(t, RSTART + 3, RLENGTH - 3)
        n = split(t, a, "/"); t = a[n]
      } else if (index(t, "#")) sub(/^.*#/, "", t)
      if (trk == "trello") return (length(t) == 8 && t ~ /^[A-Za-z0-9]+$/) ? t : ""
      if (t ~ /^[A-Za-z][A-Za-z0-9_]*-[0-9]+$/) sub(/^.*-/, "", t)
      if (t ~ /^[0-9]+$/) { sub(/^0+/, "", t); return (t == "" ? "" : t) }
      return ""
    }
    NR > 1 {
      l = $0; sub(/\r$/, "", l)
      if (!match(tolower(l), /^[ \t>*_-]*(blocked by|depends on)[ \t*_]*:/)) next
      rest = substr(l, RLENGTH + 1); sub(/^[ \t*_]+/, "", rest); gsub(/,/, " ", rest)
      n = split(rest, tok, /[ \t]+/)
      for (i = 1; i <= n; i++) {
        if (tok[i] == "") continue
        k = norm(tok[i]); if (k == "") break
        if (!(k in seen)) { seen[k] = 1; print k }
      }
    }'
}

blk_keys() {
  local key=$1 upd=$2 d f out
  d="$(project_dir)/blockers"; f="$d/$key"
  if [ -n "$upd" ] && [ -f "$f" ] && [ "$(head -n 1 "$f")" = "$upd" ]; then tail -n +2 "$f"; return 0; fi
  out=$(trk show "$key") || return 1
  out=$(printf '%s\n' "$out" | blk_parse)
  # select --print keeps no cache
  if ! _print_pure; then mkdir -p "$d" && { printf '%s\n' "$upd"; [ -z "$out" ] || printf '%s\n' "$out"; } > "$f.tmp" && mv "$f.tmp" "$f"; fi
  [ -z "$out" ] || printf '%s\n' "$out"
}

# _blk_state <key>: open | closed | none — open when the list holds it, else `state` once per tick; 1 on an API error
_blk_state() {
  local s
  if grep -qxF -- "$1" "$TICK_TMP/open.keys" 2>/dev/null; then echo open; return 0; fi
  s=$(awk -F '\t' -v k="$1" '$1 == k { print $2; exit }' "$TICK_TMP/state" 2>/dev/null)
  if [ -z "$s" ]; then
    s=$(trk state "$1") || return 1
    printf '%s\t%s\n' "$1" "$s" >> "$TICK_TMP/state"
  fi
  echo "$s"
}

# _blk_cycle <key>: 0 when the Blocked by lines of the listed issues ($TICK_TMP/blockers) lead from <key> back to it
_blk_cycle() {
  awk -F '\t' -v s="$1" '
    { e[$1] = e[$1] " " $2 }
    END {
      top = 0; n = split(e[s], a, " "); for (i = 1; i <= n; i++) st[++top] = a[i]
      while (top > 0) {
        k = st[top--]; if (k == s) exit 0
        if (k in seen) continue; seen[k] = 1
        n = split(e[k], a, " "); for (i = 1; i <= n; i++) st[++top] = a[i]
      }
      exit 1
    }' "$TICK_TMP/blockers"
}

blk_filter() {
  local raw="$QUEUE.raw" cls prio created key labels title change native upd bl b st open why
  # the morning report's queue (SELECT_LIST): no show or state call — its "Next" counts a blocked issue too
  [ -s "$raw" ] && [ -z "${SELECT_LIST+x}" ] || return 0
  : > "$TICK_TMP/blockers"; : > "$TICK_TMP/blk.err"
  # pass 1: the blockers of every candidate (their Blocked by lines also make the graph for the cycle check)
  while IFS="$TAB" read -r cls prio created key labels title change native <&4; do
    _has "$labels" "$L_REVIEW" && continue
    upd=$(awk -F '\t' -v k="$key" '$1 == k { print $2; exit }' "$TICK_TMP/updated" 2>/dev/null)
    if bl=$(blk_keys "$key" "$upd"); then
      [ -z "$bl" ] || printf '%s\n' "$bl" | awk -v k="$key" 'NF { print k "\t" $0 }' >> "$TICK_TMP/blockers"
    else printf '%s\n' "$key" >> "$TICK_TMP/blk.err"; fi
  done 4< "$raw"
  # pass 2: keep the issues whose every blocker is closed
  : > "$raw.ok"
  while IFS= read -r line <&4; do
    IFS="$TAB" read -r cls prio created key labels title change native <<EOF
$line
EOF
    if _has "$labels" "$L_REVIEW"; then printf '%s\n' "$line" >> "$raw.ok"; continue; fi
    if grep -qxF -- "$key" "$TICK_TMP/blk.err"; then
      echo "SKIP $key blocked (its text could not be read for Blocked by lines — tracker show failed)"; continue
    fi
    bl=$(awk -F '\t' -v k="$key" '$1 == k { print $2 }' "$TICK_TMP/blockers")
    if [ -z "$bl" ]; then printf '%s\n' "$line" >> "$raw.ok"; continue; fi
    if printf '%s\n' "$bl" | grep -qxF -- "$key"; then echo "SKIP $key blocked-unknown (blocked by itself)"; continue; fi
    if _blk_cycle "$key"; then echo "SKIP $key blocked-unknown (a cycle of Blocked by lines)"; continue; fi
    open=""; why=""
    for b in $bl; do
      if ! st=$(_blk_state "$b"); then why="blocked (the state of $b could not be read)"; break; fi
      case "$st" in
        closed) ;;
        open) open="$open${open:+, }$b" ;;
        *) why="blocked-unknown ($b does not exist)"; break ;;
      esac
    done
    if [ -n "$why" ]; then echo "SKIP $key $why"
    elif [ -n "$open" ]; then echo "SKIP $key blocked by $open"
    else printf '%s\n' "$line" >> "$raw.ok"; fi
  done 4< "$raw"
  mv "$raw.ok" "$raw"
}

# --- split: an issue above its size ceiling (docs/autopilot.md#large-issues) --------------------------------------
# _size_rank <S|M|L>: 1 2 3 (anything else 0)
_size_rank() { case "$1" in S) echo 1 ;; M) echo 2 ;; L) echo 3 ;; *) echo 0 ;; esac; }

# split_parse: stdin = the session's final message → stdout = the `## SPLIT PROPOSAL` section as TSV, one child per
# line: n <TAB> title <TAB> scope line 1 [<TAB> 2 [<TAB> 3]]; 1 (`WHY <TAB> <reason>` on stdout, SPLIT_WHY in the same
# shell) when there is no such section or it
# breaks the format: 2–6 children `### <n>. <title>` numbered 1, 2, … in order, each followed by 1–3 scope lines
split_parse() {
  local out
  out=$(awk '
    function clean(s) { gsub(/\t/, " ", s); gsub(/\r/, "", s); sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function bad(m) { if (why == "") why = m }
    /^[ \t]*```/ { next }
    { l = clean($0) }
    l ~ /^#+[ \t]*SPLIT PROPOSAL/ { on = 1; found = 1; next }
    !on { next }
    l ~ /^[*`_ ]*AUTOPILOT:/ { on = 0; next }
    l ~ /^###[ \t]/ {
      t = l; sub(/^###[ \t]+/, "", t)
      if (!match(t, /^[0-9]+[.)][ \t]+/)) { bad("a child heading without its number: " l); next }
      num = substr(t, 1, RLENGTH); sub(/[.)].*$/, "", num); t = substr(t, RLENGTH + 1)
      gsub(/^[*_ ]+|[*_ ]+$/, "", t)
      n++; if (num + 0 != n) bad("child " num " is not number " n " in order")
      if (t == "") bad("child " n " has no title")
      title[n] = substr(t, 1, 120); k[n] = 0; next
    }
    l ~ /^#+[ \t]/ { on = 0; next }
    on && n > 0 && l != "" { s = l; sub(/^[-*][ \t]+/, "", s); k[n]++; if (k[n] <= 3) sc[n, k[n]] = substr(s, 1, 300) }
    END {
      if (!found) { print "WHY\tno ## SPLIT PROPOSAL section"; exit }
      if (n < 2 || n > 6) bad(n " children (2-6 expected)")
      for (i = 1; i <= n; i++) {
        if (k[i] < 1) bad("child " i " has no scope line")
        if (k[i] > 3) bad("child " i " has " k[i] " scope lines (1-3 expected)")
      }
      if (why != "") { print "WHY\t" why; exit }
      for (i = 1; i <= n; i++) {
        printf "%d\t%s", i, title[i]
        for (j = 1; j <= k[i]; j++) printf "\t%s", sc[i, j]
        printf "\n"
      }
    }')
  case "$out" in "WHY$TAB"*) SPLIT_WHY=${out#WHY"$TAB"}; printf '%s\n' "$out"; return 1 ;; esac
  SPLIT_WHY=""
  printf '%s\n' "$out"
}

# split_check <change> <final message>: after a propose session that ended NEEDS HUMAN (step.sh) — with split on, a
# Size in tasks.md above the issue's ceiling (STEP_MAX_SIZE) and a valid SPLIT PROPOSAL → .autopilot/split.tsv; an
# unreadable section adds a note to REPORT and leaves the ordinary park
split_check() {
  local c=$1 size
  [ "$CFG_SPLIT" != off ] || return 0
  size=$(_size_of_file "$WT/$SD/changes/$c/tasks.md")
  [ "$(_size_rank "$size")" -gt "$(_size_rank "${STEP_MAX_SIZE:-$CFG_MAX_SIZE}")" ] || return 0
  SPLIT_WHY=""
  if printf '%s\n' "$2" | split_parse > "$WT/.autopilot/split.tsv.tmp"; then
    mv "$WT/.autopilot/split.tsv.tmp" "$WT/.autopilot/split.tsv"
    echo "INFO split proposal: $(awk 'END { print NR }' "$WT/.autopilot/split.tsv") children (size $size > max_size ${STEP_MAX_SIZE:-$CFG_MAX_SIZE}, split = $CFG_SPLIT)"
  else
    SPLIT_WHY=$(sed -n 's/^WHY	//p' "$WT/.autopilot/split.tsv.tmp"); rm -f "$WT/.autopilot/split.tsv.tmp"
    [ -z "${REPORT:-}" ] || printf '\nRegent autopilot: size %s is above max_size %s, but the split proposal could not be read (%s) — no child issues.\n' \
      "$size" "${STEP_MAX_SIZE:-$CFG_MAX_SIZE}" "$SPLIT_WHY" >> "$REPORT"
  fi
}

# _ref <key>: how an issue is named in a body — #12 (GitHub, GitLab), the card URL (Trello), the key (Jira links it)
_ref() { case "$CFG_TRACKER" in trello) printf 'https://trello.com/c/%s' "$1" ;; jira) printf '%s' "$1" ;; *) printf '#%s' "$1" ;; esac; }

# _split_labels <parent labels>: the children's labels — the opt-in label, the parent's labels that are a type.<type>
# candidate (candidate_rank: as the parent carries them; a native value is no label and is not copied) and regent-spec
# when the parent carries it (it only lowers the autonomy)
_split_labels() {
  local out=$CFG_LABEL l v cands=""
  for v in "$CFG_TYPE_BUGFIX" "$CFG_TYPE_FEATURE" "$CFG_TYPE_REFACTOR"; do [ "$v" = off ] || cands="$cands,$v"; done
  while IFS= read -r l; do
    [ -n "$l" ] && [ "$(candidate_rank "$cands" "$l")" != 0 ] && ! _has "$out" "$l" && out="$out,$l"
  done <<EOF
$(printf '%s\n' "$1" | tr ',' '\n')
EOF
  _has "$1" "$L_A_SPEC" && out="$out,$L_A_SPEC"
  printf '%s' "$out"
}

# split_create <key> <labels> <title>: the children of the worktree's .autopilot/split.tsv (WT, BRANCH: the parent's)
# — `create` each in order with the scope, a link to the parent and `Blocked by:` the previous child (each created
# key kept in .autopilot/split.created, so a retry creates only the missing ones, and in <project dir>/split.children,
# which admits the bot-written child to the queue); then the parent's checklist comment,
# +regent-epic -regent-needs-human -regent-working, the worktree removed (its .autopilot/ kept under done/) and the
# oversized Draft's branch deleted locally (never pushed); SPLIT_KEYS = the children. 0 done · 2 a tracker error ·
# 97 shadow mode
split_create() {
  local key=$1 labels=$2 title=$3 f="$WT/.autopilot/split.tsv" made="$WT/.autopilot/split.created" b="$TICK_TMP/child.md"
  local n t s1 s2 s3 l ck prev="" m lab list="" br=$BRANCH
  ap_write "the split of $key into child issues" || return 97
  [ -s "$f" ] || { echo "ERROR no split proposal in $f"; return 2; }
  m=$(awk 'END { print NR }' "$f"); lab=$(_split_labels "$labels"); SPLIT_KEYS=""
  while IFS="$TAB" read -r n t s1 s2 s3 <&5; do
    ck=$(awk -F '\t' -v n="$n" '$1 == n { print $2 }' "$made" 2>/dev/null)
    if [ -z "$ck" ]; then
      { for l in "$s1" "${s2:-}" "${s3:-}"; do [ -z "$l" ] || printf '%s\n' "$l"; done
        printf '\nPart %s of %s of %s — %s.\n' "$n" "$m" "$(_ref "$key")" "$title"
        [ -z "$prev" ] || printf 'Blocked by: %s\n' "$(_ref "$prev")"
        printf '\nCreated by Regent autopilot from the split proposal of %s (larger than max_size).\n' "$(_ref "$key")"
      } > "$b"
      ck=$(trk create "$t" "$b" "$lab") && [ -n "$ck" ] || { echo "ERROR tracker create failed for child $n of $key"; return 2; }
      printf '%s\t%s\n' "$n" "$ck" >> "$made"
      printf '%s\t%s\n' "$ck" "$key" >> "$(project_dir)/split.children"
      echo "INFO split of $key: child $n → $ck ($t)"
    fi
    list="$list- [ ] $(_ref "$ck") — $t${prev:+ (blocked by $(_ref "$prev"))}
"
    prev=$ck; SPLIT_KEYS="$SPLIT_KEYS${SPLIT_KEYS:+, }$(_ref "$ck")"
  done 5< "$f"
  if [ ! -f "$WT/.autopilot/split.commented" ]; then
    _post "$key" "Regent autopilot: split into $m issues (split = $CFG_SPLIT) — this issue is an epic now (\`$L_EPIC\`: autopilot does not run it); each child waits for the one before it.

$list
The oversized Draft on branch \`$br\` was not pushed and is deleted locally (its logs stay on the host)." || return 2
    : > "$WT/.autopilot/split.commented"
  fi
  # shellcheck disable=SC2046
  trk label "$key" "+$L_EPIC" "-$L_NEEDS" "-$L_WORKING" $(attn_why_off "$labels") || return 2
  _remove_worktree
  if [ -e "$WT/.git" ]; then echo "WARN the worktree $WT stays — the branch $br is not deleted"
  else git branch -q -D "$br" < /dev/null 2>/dev/null && echo "INFO branch $br deleted (never pushed)"; fi
  return 0
}

# split_child <key> <author>: 0 when the issue is a child of a split, so its author (the bot account, not in
# allowed_authors) does not make it foreign — either <project dir>/split.children names it (the host that created it),
# or, on any host: its author is the token's own login (_whoami), its text holds the marker line `Created by Regent
# autopilot from the split proposal of <parent ref>` (_split_parent: `show`, cached by `updated`) and that parent is
# in this tick's list ($TICK_TMP/list.queue) with regent-epic and an author of allowed_authors. A key admitted that
# way is appended to split.children. The morning report's queue (SELECT_LIST) reads split.children only (no API call)
split_child() {
  local key=$1 author=${2:-} me parent pauthor plabels
  awk -F '\t' -v k="$key" '$1 == k { f = 1 } END { exit !f }' "$(project_dir)/split.children" 2>/dev/null && return 0
  [ -n "$author" ] && [ -z "${SELECT_LIST+x}" ] && [ -f "$TICK_TMP/list.queue" ] || return 1
  me=$(_whoami) && [ -n "$me" ] || return 1
  [ "$(_lower "$author")" = "$(_lower "$me")" ] || return 1
  parent=$(_split_parent "$key") && [ -n "$parent" ] || return 1
  pauthor=$(awk -F '\t' -v k="$parent" '$1 == k { print $2; exit }' "$TICK_TMP/list.queue")
  plabels=$(awk -F '\t' -v k="$parent" '$1 == k { print $3; exit }' "$TICK_TMP/list.queue")
  [ -n "$pauthor" ] && _has "$plabels" "$L_EPIC" && _author_ok "$pauthor" || return 1
  _print_pure || printf '%s\t%s\n' "$key" "$parent" >> "$(project_dir)/split.children"
  return 0
}

# _whoami: the tracker token's login — `whoami` once a day (<project dir>/whoami: `<epoch> <login>`); 1 on an API error
_whoami() {
  local f now t me
  f="$(project_dir)/whoami"; now=$(ap_now)
  if [ -f "$f" ] && read -r t me < "$f" && [ -n "${me:-}" ]; then
    case "$t" in ''|*[!0-9]*) ;; *) [ $((now - t)) -lt 86400 ] && [ "$t" -le "$now" ] && { echo "$me"; return 0; } ;; esac
  fi
  me=$(trk whoami) && [ -n "$me" ] || return 1
  _print_pure || { mkdir -p "$(project_dir)" && printf '%s %s\n' "$now" "$me" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"; }
  echo "$me"
}

# _unref <ref>: the key of an issue reference as _ref writes it — #12 → 12, a Trello card URL → its short link, a Jira
# key → itself
_unref() {
  case "$CFG_TRACKER:$1" in
    trello:https://trello.com/c/?*) printf '%s' "${1#https://trello.com/c/}" | sed 's#/.*##' ;;
    trello:*) ;;
    jira:*) jira_key_ok "$1" && printf '%s' "$1" ;;
    *:\#?*) case "${1#\#}" in *[!0-9]*) ;; *) printf '%s' "${1#\#}" ;; esac ;;
  esac
}

# _split_parent <key>: the parent key of the issue's marker line (empty when none); its `show` is kept in
# <project dir>/children/<key> with the list's `updated` (read again only when it changed); 1 when show failed
_split_parent() {
  local key=$1 d f upd out ref
  d="$(project_dir)/children"; f="$d/$key"
  upd=$(awk -F '\t' -v k="$key" '$1 == k { print $2; exit }' "$TICK_TMP/updated" 2>/dev/null)
  if [ -n "$upd" ] && [ -f "$f" ] && [ "$(head -n 1 "$f")" = "$upd" ]; then sed -n 2p "$f"; return 0; fi
  out=$(trk show "$key") || return 1
  ref=$(printf '%s\n' "$out" | sed -n 's/^Created by Regent autopilot from the split proposal of \([^ ]*\).*$/\1/p' | head -n 1)
  ref=${ref%.}; ref=${ref%,}
  out=$(_unref "$ref")
  if ! _print_pure; then mkdir -p "$d" && printf '%s\n%s\n' "$upd" "$out" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"; fi
  printf '%s\n' "$out"
}

# _split_act <key> <step> <report>: select_act's needs-human after a propose that left .autopilot/split.tsv — nothing is
# pushed; split = auto: split_create at once (a failure falls back to the propose-mode park); propose: the parking
# comment asks for /regent approve-split
_split_act() {
  local key=$1 step=$2 report=$3 rc list
  echo "INFO not pushed: a split proposal waits (the oversized Draft stays local)"
  if [ "$CFG_SPLIT" = auto ]; then
    split_create "$key" "$PICK_LABELS" "$PICK_TITLE"; rc=$?
    if [ "$rc" -eq 0 ]; then TICK_OUTCOME=split; return 0; fi
    [ "$rc" -ne 97 ] || return 2
    echo "WARN the split of $key stopped — parked for a person (/regent approve-split creates the rest)"
  fi
  list=""
  grep -q 'SPLIT PROPOSAL' "$report" 2>/dev/null || list=$(awk -F '\t' '{ printf "\n%d. %s — %s", $1, $2, $3 }' "$WT/.autopilot/split.tsv")
  attn_prepare needs-human split "$report" "the change is larger than its max_size — a split proposal waits"
  _post "$key" "$ATTN_HEAD

Regent autopilot: needs a person (\`$step\`, branch \`$BRANCH\`, not pushed) — the change is larger than its max_size. Comment \`/regent approve-split\` to open the child issues of the split proposal (this issue becomes an epic, \`$L_EPIC\`), or answer in a comment and remove the \`$L_NEEDS\` label to go on with it as one change.

$(cat "$report" 2>/dev/null)${list:+

## SPLIT PROPOSAL (as read by the runner)$list}$(_audit_tail "$key")" || return 2
  # shellcheck disable=SC2086
  trk label "$key" "-$L_WORKING" "+$L_NEEDS" $ATTN_WHY || return 2
  attn_park "$key" needs-human "$step"
  return 3
}

# --- idle chores (docs/autopilot.md#idle-chores) --------------------------------------------------------------------
L_CHORE=regent-chore
STALE_TITLE="Regent: files changed outside the cycle"

# _chore_dir: where the chores' timestamps live — the project dir, the shadow dir in shadow mode
_chore_dir() { if shadow_on; then echo "$SHADOW_DIR"; else project_dir; fi; }

# chore_pick: select_next's last resort — only when the queue holds no runnable issue at all and nothing was held
# back by the budget: a dependency update in flight (its worktree wt/chore-deps-*), else the first chore of idle.chores
# whose timestamp <dir>/chore.<name> is idle.every_days old; stale costs nothing, dependency-update is estimated as a
# whole M apply and needs an MR slot (wip.max_open_mrs). Sets PICK_* like select_next; shadow mode: the timestamp is
# written at the pick (the chore is assumed done)
chore_pick() {
  local d now w ch last key est mrs c=""
  [ -n "$CFG_IDLE_CHORES" ] && [ -z "${SELECT_LIST+x}" ] || return 1
  [ ! -s "$QUEUE" ] && [ "${SELECT_BUDGET:-0}" = 0 ] || return 1
  d=$(_chore_dir); now=$(ap_now)
  for w in "$(project_dir)"/wt/chore-deps-*; do [ -e "$w/.git" ] && { c=$(basename "$w"); break; }; done
  for ch in $( { [ -z "$c" ] || echo dependency-update; printf '%s' "$CFG_IDLE_CHORES" | tr ',' '\n'; } | awk 'NF && !s[$0]++'); do
    case "$ch" in
      stale) key=chore-stale; est=0.00 ;;
      dependency-update) key=${c:-chore-deps-$(ap_date "$now" '%Y-%m-%d')}; est=$(_mul "$(select_estimate apply M)" "$(_typical_tasks M)") ;;
      *) continue ;;
    esac
    if [ "$key" != "$c" ]; then
      last=$(cat "$d/chore.$ch" 2>/dev/null); case "$last" in ''|*[!0-9]*) last=0 ;; esac
      if [ $((now - last)) -lt $((CFG_IDLE_EVERY_DAYS * 86400)) ]; then
        echo "SKIP $key idle chore: ran $(( (now - last) / 86400 )) d ago (idle.every_days = $CFG_IDLE_EVERY_DAYS)"; continue
      fi
    fi
    if ! _fits "$est" "$LIMITS_REMAINING"; then echo "SKIP $key $ch est=$est × ${LIMITS_FIT:-1.3} > remaining=$LIMITS_REMAINING"; continue; fi
    if [ "$ch" = dependency-update ] && [ "$key" != "$c" ]; then
      # mr-open counts the MRs of the branch prefix; its key argument (any valid key) is not used
      mrs=$(trk mr-open 1) || { echo "WARN  tracker mr-open failed — no dependency update"; continue; }
      shadow_on && mrs=$((mrs + $(shadow_open_mrs)))
      if [ "$mrs" -ge "$CFG_WIP_MAX_OPEN_MRS" ]; then
        echo "SKIP $key $ch wip: $mrs open MRs (wip.max_open_mrs = $CFG_WIP_MAX_OPEN_MRS)"; continue
      fi
    fi
    if shadow_on && [ -f "${SHADOW_STATE:-}" ] && [ "$key" = "$c" ]; then continue; fi
    PICK_KEY=$key; PICK_CHANGE=$key; PICK_STEP=$ch; PICK_TITLE="idle chore $ch"; PICK_LABELS=""; PICK_APPROVED=0
    PICK_EST=$est; PICK_SIZE=M; PICK_TYPE=-; PICK_AUTONOMY=$CFG_AUTONOMY; PICK_TASKS=""; PICK_NEW=0
    PICK_CLASS=2; PICK_PRIO=99; PICK_CREATED=-
    _expire_pick "$est"
    echo "PICK $key $ch est=$est remaining=$LIMITS_REMAINING size=M (idle chore)${PICK_EXPIRE:+ expire=$PICK_EXPIRE}${PICK_WEEKLY:+ weekly_expire=$PICK_WEEKLY}$(_route_pick "$ch" M)"
    shadow_on && printf '%s\n' "$now" > "$d/chore.$ch"
    return 0
  done
  return 1
}

# chore_run_pick: runs the picked chore — its timestamp first (a chore that fails waits idle.every_days too), then
# chore_stale or chore_deps; returns the tick's exit code
chore_run_pick() {
  TICK_KEY=$PICK_KEY; TICK_STEP=$PICK_STEP
  printf '%s\n' "$(ap_now)" > "$(project_dir)/chore.$PICK_STEP"
  case "$PICK_STEP" in
    stale) chore_stale ;;
    dependency-update) chore_deps ;;
    *) return 2 ;;
  esac
}

# _stale_last <key>: the list ("- " lines) the issue holds now — its newest runner comment with a list, else its body
_stale_last() {
  local c
  c=$(trk comments "$1" "$EPOCH_ISO") || return 1
  c=$(printf '%s\n' "$c" | awk -F '\t' '$3 ~ /^Regent autopilot: files changed outside the cycle/ { b = $3 } END { print b }')
  if [ -n "$c" ]; then printf '%s\n' "$c" | awk '{ gsub(/\\n/, "\n"); gsub(/\\t/, "\t"); gsub(/\\\\/, "\\"); print }'
  else trk show "$1" || return 1; fi | grep '^- '
}

# chore_stale: `sdd-check.sh stale` on origin/<base> (the detached worktree wt/_triage) — a non-empty list → the open
# issue titled STALE_TITLE with the label regent-chore (found with `labeled` and `show`) gets a comment when its list
# changed; none open → a new issue, unless the list equals the last one reported (<project dir>/stale.reported: a person
# closed it). Outcome advanced (a tracker write), none (silent); 2 on a tracker or git error
chore_stale() {
  local rc out list k t found="" pd f="$TICK_TMP/stale.md"
  pd=$(project_dir)
  triage_worktree; rc=$?
  [ "$rc" -eq 0 ] || return 2
  out=$(cd "$WT" && bash "$SDD_CHECK" stale 2>&1)
  list=$(printf '%s\n' "$out" | sed -n 's/^WARN  */- /p')
  TICK_OUTCOME=none
  if [ -z "$list" ]; then echo "INFO stale: no file of an archived change was touched outside the cycle"; return 0; fi
  out=$(trk labeled "$L_CHORE") || { echo "ERROR tracker labeled $L_CHORE failed"; return 2; }
  for k in $(printf '%s\n' "$out" | cut -f1); do
    t=$(trk show "$k" | head -n 1) || return 2
    [ "$t" = "$STALE_TITLE" ] && { found=$k; break; }
  done
  if [ -n "$found" ]; then
    if [ "$(_stale_last "$found")" = "$list" ]; then echo "INFO stale: the list on issue $found is unchanged"
    else
      _post "$found" "Regent autopilot: files changed outside the cycle — the list changed (\`sdd-check.sh stale\` on \`$(_base_branch)\`, $(ap_date "$(ap_now)" '%Y-%m-%d')):

$list" || return 2
      TICK_OUTCOME=advanced; echo "INFO stale: the new list commented on issue $found"
    fi
  elif [ "$(cat "$pd/stale.reported" 2>/dev/null)" = "$list" ]; then
    echo "INFO stale: unchanged since the last report (its issue was closed) — no new issue"
  else
    printf 'Regent autopilot found commits that changed the files of archived changes outside the SDD cycle (`sdd-check.sh stale` on `%s`, %s) — the main specs may no longer describe the code:\n\n%s\n\nFor each: a follow-up change (`/regent:propose`), a spec fix, or nothing when the spec still holds. Autopilot comments here when the list changes; close the issue when it is handled.\n' \
      "$(_base_branch)" "$(ap_date "$(ap_now)" '%Y-%m-%d')" "$list" > "$f"
    k=$(trk create "$STALE_TITLE" "$f" "$L_CHORE") && [ -n "$k" ] || { echo "ERROR tracker create failed"; return 2; }
    TICK_OUTCOME=advanced; echo "INFO stale: issue $k created"
  fi
  printf '%s\n' "$list" > "$pd/stale.reported"
  return 0
}

# deps_green <stream-json>: 0 when the session's last Bash `make check` came after its last `git commit` and succeeded
# (its tool_result not is_error) — the verification of a dependency update
deps_green() {
  [ "$(jq -R -s -r '[split("\n")[] | fromjson? | select(type == "object")] as $all
    | [range(0; $all | length) as $i | $all[$i] | select(.type == "assistant") | .message.content[]?
       | select(.type == "tool_use" and .name == "Bash") | {i: $i, id, c: (.input.command // "")}] as $u
    | ([$all[] | select(.type == "user") | .message.content[]? | select(.type == "tool_result")
       | {key: (.tool_use_id // ""), value: (.is_error // false)}] | from_entries) as $e
    | ([$u[] | select(.c | test("git( [^ ]+)* commit")) | .i] | max // -1) as $lc
    | [$u[] | select(.c | test("^\\s*make( -[^ ]+)* check\\b")) | select(.i > $lc) | $e[.id]] | last
    | if . == false then "green" else "no" end' "$1" 2>/dev/null)" = green ]
}

# chore_deps: the dependency update — the worktree on <branch_prefix>chore-deps-<date> from origin/<base> (its name
# exempts it from the dependency park rule, rules.sh), the session `/regent:dependency-update` with the apply write
# profile, judge; advanced with commits → push and the MR `chore: update dependencies (<date>)`; advanced without →
# none (the branch deleted); needs-human / failed → a draft MR with the report when it has commits (not after a write
# outside the profile), else the report in the log; retry keeps the worktree (the chore in flight goes on)
chore_deps() {
  local c=$PICK_CHANGE key=$PICK_KEY rc budget base n desc day
  day=${c#chore-deps-}
  worktree_for "$c" < /dev/null; rc=$?
  [ "$rc" -eq 0 ] || return 2
  rm -f "$WT/.autopilot/scope-violation"
  JSTEP=dependency-update; STEP_AUTONOMY=$CFG_AUTONOMY; STEP_MAX_SIZE=$CFG_MAX_SIZE; STEP_TYPE=""; STEP_TASKS=""
  if ! _setup; then
    echo "INFO dependency-update: setup_cmd failed — $(tail -n 3 "$WT/.autopilot/setup.log" | tr '\n' ' ')"
    TICK_OUTCOME=failed; _remove_worktree; return 3
  fi
  limits_check
  if _ge 0 "$LIMITS_REMAINING"; then echo "INFO limits: $LIMITS_REASON — no session"; return 12; fi
  if [ -e "$STOP_FILE" ]; then echo "INFO kill switch set ($STOP_FILE) — no session started"; return 11; fi
  budget=$(LC_ALL=C awk -v a="$CFG_BUDGET_PER_STEP_USD" -v b="$LIMITS_REMAINING" 'BEGIN { printf "%.2f", (a + 0 < b + 0) ? a : b }')
  START_COMMIT=$(git -C "$WT" rev-parse HEAD 2>/dev/null)
  SPENT_BEFORE=$(_task_spent "$key")
  PROMPT="/regent:dependency-update — unattended, on branch $BRANCH"
  route_for dependency-update
  echo "INFO session: $PROMPT (max \$$budget, $(route_text))"
  run_session "" dependency-update "$PROMPT" "$budget"
  judge "$key" "" dependency-update
  _outcome "$OUTCOME" dependency-update "$REPORT"
  TICK_OUTCOME=$OUTCOME
  base=$(_base_branch)
  n=$(git -C "$WT" rev-list --count "origin/$base..HEAD" 2>/dev/null || echo 0)
  desc="$TICK_TMP/mr.md"
  case "$OUTCOME" in
    advanced)
      if [ "$n" = 0 ]; then
        echo "INFO dependency-update: nothing to update — no MR"; TICK_OUTCOME=none
        _remove_worktree; git branch -q -D "$BRANCH" < /dev/null 2>/dev/null; return 0
      fi
      { printf 'Dependency update by Regent autopilot (idle chore, `/regent:dependency-update` on `%s`); every update kept only with a green `make check`.\n\n' "$BRANCH"
        sed '/^[*`_ ]*AUTOPILOT:/d' "$REPORT" 2>/dev/null
        printf '\n---\nRegent autopilot · ≈ $%s in sessions · branch `%s`\n' "$(_task_spent "$key")" "$BRANCH"; } > "$desc"
      _audit_mr "$key" "$desc" ready
      _open_mr ready "chore: update dependencies ($day)" "$desc" || { echo "ERROR the MR failed — the next idle tick tries again"; return 3; }
      _remove_worktree; return 0 ;;
    retry) return 3 ;;
    limit) return 12 ;;
    stopped) return 11 ;;
  esac
  # needs-human, failed: a person decides
  if [ -s "$WT/.autopilot/scope-violation" ]; then
    echo "INFO dependency-update parked ($OUTCOME), not pushed: the session wrote outside its profile — worktree $WT kept"
    return 3
  fi
  if [ "$n" != 0 ]; then
    { printf 'Dependency update by Regent autopilot that needs a person (%s): read the report, then finish or close this MR.\n\n' "$OUTCOME"
      sed '/^[*`_ ]*AUTOPILOT:/d' "$REPORT" 2>/dev/null; _audit_tail "$key"; } > "$desc"
    _open_mr draft "chore: update dependencies ($day)" "$desc" || echo "WARN the draft MR failed"
  else
    echo "INFO dependency-update parked ($OUTCOME), nothing committed — $(head -n 5 "$REPORT" 2>/dev/null | tr '\n' ' ')"
  fi
  _remove_worktree
  [ -e "$WT/.git" ] || [ "$n" != 0 ] || git branch -q -D "$BRANCH" < /dev/null 2>/dev/null
  return 3
}
