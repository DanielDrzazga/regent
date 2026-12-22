#!/usr/bin/env bash
# sdd-check.sh — deterministic validation of SDD artifacts in a project (read-only, except renumber).
#
# What can be counted is counted by the script, not the model: delta format, task checkboxes, AC
# coverage by tasks, REQ number collisions, AC loss on merge into the main spec, code drift since verification.
#
# Usage (in the project root):  bash ${CLAUDE_PLUGIN_ROOT}/scripts/sdd-check.sh <mode> [arguments]
#   change <name>         change structure: Status, delta, tasks, AC coverage by tasks
#   preflight <name>      delta vs ai/specs/ (also of the default branch): REQ number collisions, MODIFIED/REMOVED of a missing REQ, AC loss
#   postmerge <name>      after merge: main specs without delta format, AC consistent with the delta
#   drift <name>          whether the change's files changed since verification (Commit HEAD from verification.md); Verdict PASS with 🔴/❌ in a table row
#   drift-key [<name>]    what the answer of drift is computed from, for a caller that caches it (dashboard.sh)
#   overlap               active changes that touch the same thing: a path of "Affected Files", a REQ or INV of a domain
#   diff <name> [base]    facts for review: disabled/removed tests, fewer assertions, files outside Affected Files;
#                         after merges of the base branch only the files the branch itself changed
#   recheck <name>        what a repeated verify has to look at: the files changed since the last round, scope narrow or full, security run or keep
#   next-req              next free REQ number (ai/specs/, active changes, archive, other branches)
#   renumber <name> <REQ> [new-REQ]  renumber an ADDED REQ in the change's files (default: to next-req)
#   status                Regent version, SDD directory and artifact language of the project, a WARN for unaccepted init drafts, then one line per active change: Status, tasks, verification
#   index                 requirements index: "domain: REQ-NNN title (AC: n)" — map of ai/specs/
#   tasks <name>          the task records of tasks.md, one per line: state (TODO|DONE|BADBOX|NOBOX) <TAB> ID <TAB> group <TAB> text
#   stale                 files of archived changes touched later outside the SDD cycle ("WARN  <archive dir>: …")
#
# ai/ above = the SDD directory: dir of .claude/regent.conf, else the sdd_dir plugin option, else ai.
# Output: lines "ERROR|WARN|INFO <file>[:<line>] <text>" + "RESULT: OK|WARN|ERROR (...)".
# Exit code: 0 = no ERROR, 1 = ERROR present, 2 = wrong usage.

set -u
LC_ALL=C
export LC_ALL

# .claude/regent.conf (written by /regent:init) — lib/regent-conf.sh, read from the working tree in both modes (LOCAL: the
# file is never in git). Sourced relative to this script, not the working directory. SD: the SDD directory (dir,
# default ai) — every path below starts with it; exported for the awk programs (ENVIRON["SD"]).
case "$0" in */*) _here=${0%/*} ;; *) _here=. ;; esac
CONF_LIB="$_here/lib/regent-conf.sh"
if [ -f "$CONF_LIB" ]; then
  # shellcheck source=lib/regent-conf.sh
  . "$CONF_LIB"
else
  conf_value() { return 0; }   # status reports the missing library as an ERROR
  conf_dir() { echo ai; }
fi
SD=$(conf_dir 2>/dev/null)
export SD

errors=0
warnings=0
err()  { echo "ERROR $*"; errors=$((errors + 1)); }
warn() { echo "WARN  $*"; warnings=$((warnings + 1)); }
info() { echo "INFO  $*"; }

# Prints the awk rules' output and adds ERROR/WARN to the counters.
emit() {
  [ -n "$1" ] || return 0
  printf '%s\n' "$1"
  e=$(printf '%s\n' "$1" | grep -c '^ERROR')
  w=$(printf '%s\n' "$1" | grep -c '^WARN')
  errors=$((errors + e))
  warnings=$((warnings + w))
}

finish() {
  r=OK
  [ $warnings -gt 0 ] && r=WARN
  [ $errors -gt 0 ] && r=ERROR
  echo "RESULT: $r (errors=$errors warnings=$warnings)"
  [ $errors -eq 0 ] && exit 0
  exit 1
}

usage() { sed -n '2,26p' "$0" | sed -E 's/^# ?//'; exit 2; }

# --- Spec parser -----------------------------------------------------------------------------
# Emits TSV records: role, file, line, kind, section, REQ, value.
# Kinds: SEC, REQ, AC, SAME (AC marked "(unchanged)"), DROP (Removed AC), REASON, WAS, INV, PLACEHOLDER.
# Skips code blocks and HTML comments — template instructions are not content.
# Markers: **Removed AC:**, **Was:**, **Reason:**, "(unchanged)" — English in every artifact language.
PARSE_AWK='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function rec(kind, val) { gsub(/\t/, " ", val); printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", role, FILENAME, FNR, kind, sec, req, val }
FNR == 1 { fence = 0; incom = 0; sec = ""; req = ""; indrop = 0 }
{
  line = $0
  sub(/\r$/, "", line)
  if (line ~ /^[ \t]*(```|~~~)/) { fence = !fence; next }
  if (fence) next
  if (incom) {
    e = index(line, "-->")
    if (!e) next
    line = substr(line, e + 3); incom = 0
  }
  while ((s = index(line, "<!--")) > 0) {
    rest = substr(line, s + 4); e = index(rest, "-->")
    if (e) line = substr(line, 1, s - 1) substr(rest, e + 3)
    else { line = substr(line, 1, s - 1); incom = 1; break }
  }
  if (line ~ /REQ-(XXX|YYY|ZZZ|NNN)|\{\{[A-Z_]+\}\}|\[(Name|Requirement name|precondition|user or system action|expected result|testable criterion|criterion|changed criterion|new criterion)[] ]/)
    rec("PLACEHOLDER", trim(line))
  if (line ~ /^## /) { sec = trim(substr(line, 4)); req = ""; rec("SEC", sec); next }
  if (line ~ /^### REQ-[0-9]+/) {
    match(line, /REQ-[0-9]+/); req = substr(line, RSTART, RLENGTH)
    t = substr(line, RSTART + RLENGTH); sub(/^:?[ \t]*/, "", t)
    rec("REQ", trim(t)); next
  }
  if (line ~ /^(#|##|###) /) { req = ""; indrop = 0; next }
  if (line ~ /^#+ /) next
  if (indrop && line ~ /^[ \t]*[-*] .*AC-[0-9]+/ && line !~ /^[ \t]*[-*] \[[ xX]\]/) {
    rest = line
    while (match(rest, /AC-[0-9]+/)) { rec("DROP", substr(rest, RSTART, RLENGTH)); rest = substr(rest, RSTART + RLENGTH) }
    next
  }
  if (line !~ /^[ \t]*[-*] / && line !~ /^[ \t]*$/) indrop = 0
  if (line ~ /^[ \t]*[-*] \[[ xX]\]/) indrop = 0
  if (req != "" && line ~ /^[ \t]*[-*] (\[[ xX]\] )?(\*\*)?AC-[0-9]+/) {
    match(line, /AC-[0-9]+/); a = substr(line, RSTART, RLENGTH); rec("AC", a)
    if (line ~ /\(unchanged\)/) rec("SAME", a)
    next
  }
  if (req != "" && line ~ /^\*\*Removed AC:?\*\*/) {
    rest = line; sub(/^\*\*Removed AC:?\*\*/, "", rest)
    while (match(rest, /AC-[0-9]+/)) { rec("DROP", substr(rest, RSTART, RLENGTH)); rest = substr(rest, RSTART + RLENGTH) }
    indrop = 1   # following list items ("- AC-3 — reason") are removed AC too
    next
  }
  if (req != "" && line ~ /^\*\*Reason:?\*\*/) { rec("REASON", ""); next }
  if (line ~ /^\*\*Was:?\*\*/) { rec("WAS", ""); next }
  if (line ~ /INV-[0-9]+/ && toupper(sec) ~ /^INVARIANTS/) { match(line, /INV-[0-9]+/); rec("INV", substr(line, RSTART, RLENGTH)) }
}
'

# Shared rule functions (section key, domain from the file name).
RULES_LIB='
BEGIN { FS = "\t"; S = ENVIRON["SD"] }
function key(s) {
  s = toupper(s)
  if (s ~ /^ADDED/) return "ADDED"
  if (s ~ /^MODIFIED/) return "MODIFIED"
  if (s ~ /^REMOVED/) return "REMOVED"
  if (s ~ /^INVARIANTS/) return "INVARIANTS"
  if (s ~ /^NOTES/) return "NOTES"
  return ""
}
function dom(f,   n, p, d) { n = split(f, p, "/"); d = p[n]; sub(/\.md$/, "", d); return d }
'

# tasks.md parser — records: T, file, line, state (TODO/DONE/BADBOX/NOBOX), group, ID, text.
TASK_AWK='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function rec(st, id, txt) { gsub(/\t/, " ", txt); printf "T\t%s\t%s\t%s\t%s\t%s\t%s\n", FILENAME, FNR, st, grp, id, txt }
FNR == 1 { fence = 0; grp = "" }
{
  line = $0
  sub(/\r$/, "", line)
  if (line ~ /^[ \t]*(```|~~~)/) { fence = !fence; next }
  if (fence) next
  if (line ~ /^## /) { grp = trim(substr(line, 4)); next }
  id = ""
  if (match(line, /T-[0-9]+/)) id = substr(line, RSTART, RLENGTH)
  if (line ~ /^[ \t]*- \[\]/) { rec("BADBOX", id, trim(line)); next }
  if (line ~ /^[ \t]*- \[.\]/) {
    box = substr(line, index(line, "[") + 1, 1)
    st = (box == " ") ? "TODO" : ((box == "x" || box == "X") ? "DONE" : "BADBOX")
    rec(st, id, trim(line)); next
  }
  if (line ~ /^[ \t]*[-*] T-[0-9]+/) rec("NOBOX", id, trim(line))
}
'

parse() { role=$1; shift; [ $# -gt 0 ] || return 0; awk -v role="$role" "$PARSE_AWK" "$@"; }
# parse over a newline-separated file list ($2): names with spaces stay whole.
parse_list() {
  role=$1; list=$2; set --
  while IFS= read -r f; do [ -n "$f" ] && set -- "$@" "$f"; done <<EOF
$list
EOF
  parse "$role" "$@"
}

# Field value from the metadata table ("| Field | value |") or a "Field: value" line.
meta_field() {
  [ -f "$1" ] || return 0
  awk -v k="$2" '
    function out(v,   a) { sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v); if (v ~ /\//) print v; else { split(v, a, /[ \t]+/); print a[1] } }
    # bold and backticks (| **Status** | `Approved` |) are formatting, not the value
    { line = $0; sub(/\r$/, "", line); gsub(/[*`]/, "", line) }
    line ~ ("^\\|[ \t]*" k "[ \t]*\\|") { v = line; sub("^\\|[ \t]*" k "[ \t]*\\|", "", v); sub(/\|.*$/, "", v); out(v); exit }
    line ~ ("^" k ":[ \t]") { v = line; sub("^" k ":", "", v); out(v); exit }
  ' "$1"
}

main_specs()   { ls $SD/specs/*.md 2>/dev/null; }
change_specs() { ls $SD/changes/"$1"/specs/*.md 2>/dev/null; }
other_deltas() {
  for d in $SD/changes/*/; do
    [ -d "$d" ] || continue
    n=$(basename "$d")
    [ "$n" = archive ] || [ "$n" = "$1" ] || ls ${d}specs/*.md 2>/dev/null
  done
}

# Paths from the "Affected Files" section of design.md. A backticked token: a path or a file name;
# a word without backticks: only when it looks like a path (has "/" and an extension, or ends with "/").
# Skips HTML comments and code blocks; rejects endpoints ("/api/..."), URLs and "..".
# A bare file name gives two patterns: the file in the root and "*/name" (git pathspec matches from the root).
affected_paths() {
  [ -f "$1" ] || return 0
  awk '
    function add(t) { if (!(t in seen)) { seen[t] = 1; print t } }
    function emit(t, quoted) {
      sub(/[.:,;]+$/, "", t)
      if (t == "" || t ~ /^\[/ || t ~ /[ <>{}"]/ || t ~ /^\// || t ~ /:\/\// || t ~ /\.\./) return
      if (!quoted && !(t ~ /\// && (t ~ /\.[A-Za-z0-9]+$/ || t ~ /\/$/))) return
      if (t !~ /\// && t !~ /\.[A-Za-z0-9]+$/) return
      if (t !~ /\//) { add(t); add("*/" t); return }
      add(t)
    }
    FNR == 1 { fence = 0; incom = 0; ins = 0 }
    {
      line = $0; sub(/\r$/, "", line)
      if (line ~ /^[ \t]*(```|~~~)/) { fence = !fence; next }
      if (fence) next
      if (incom) { e = index(line, "-->"); if (!e) next; line = substr(line, e + 3); incom = 0 }
      while ((s = index(line, "<!--")) > 0) {
        rest = substr(line, s + 4); e = index(rest, "-->")
        if (e) line = substr(line, 1, s - 1) substr(rest, e + 3)
        else { line = substr(line, 1, s - 1); incom = 1; break }
      }
      if (line ~ /^#+ /) { ins = (line ~ /Affected Files/); next }
      if (!ins) next
      scan = line
      while (match(scan, /`[^`]+`/)) { emit(substr(scan, RSTART + 1, RLENGTH - 2), 1); scan = substr(scan, RSTART + RLENGTH) }
      gsub(/`[^`]*`/, " ", line)
      n = split(line, w, /[ \t|,;()]+/)
      for (i = 1; i <= n; i++) emit(w[i], 0)
    }
  ' "$1"
}

# The oldest (by date) commit recorded in tasks.md as "commit: <hash>".
oldest_recorded() {
  [ -f "$1" ] || return 0
  best=""
  bt=""
  for h in $(grep -oE 'commit: [0-9a-f]{7,40}' "$1" | sed 's/commit: //'); do
    t=$(git log -1 --format=%ct "$h" 2>/dev/null) || continue
    [ -n "$t" ] || continue
    if [ -z "$bt" ] || [ "$t" -lt "$bt" ]; then bt=$t; best=$(git rev-parse "$h" 2>/dev/null); fi
  done
  echo "$best"
}

default_branch() {
  b=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
  [ -n "$b" ] && { echo "$b"; return 0; }
  for c in main master; do
    git rev-parse -q --verify "$c^{commit}" >/dev/null 2>&1 && { echo "$c"; return 0; }
  done
  return 0
}

# Local and remote branches (without symbolic */HEAD). TRACKED mode: deltas and main specs of other
# branches are visible without a checkout. LOCAL mode: nothing under ai/ is on any ref, so the
# cross-ref number checks find nothing and only the working tree counts.
branch_refs() { git for-each-ref --format='%(refname)' refs/heads refs/remotes 2>/dev/null | grep -v '/HEAD$'; }

# REQ numbers from all branches: "ref:path:line" with section and REQ headings, in file order.
ref_req_lines() {
  refs=$(branch_refs)
  [ -n "$refs" ] || return 0
  # shellcheck disable=SC2086
  git grep -E '^(## |### REQ-[0-9]+)' $refs -- "$SD/specs/*.md" "$SD/changes/*/specs/*.md" 2>/dev/null
  return 0
}

# All taken numbers (without leading zeros): working tree + branches.
# The archive too: a removed REQ's number does not come back into use.
used_req_numbers() {
  files=$(ls $SD/specs/*.md $SD/changes/*/specs/*.md $SD/changes/archive/*/specs/*.md 2>/dev/null)
  {
    # shellcheck disable=SC2086
    [ -n "$files" ] && grep -hoE '^### REQ-[0-9]+' $files
    ref_req_lines | grep -oE ':### REQ-[0-9]+'
  } | sed 's/.*REQ-//; s/^0*//; s/^$/0/' | sort -nu
}

next_req_value() {
  max=$(used_req_numbers | tail -n 1)
  printf 'REQ-%03d\n' $((${max:-0} + 1))
}

# Records "R ref change REQ": ADDED in deltas of active changes on other branches (excluding change $1).
ref_added() {
  ref_req_lines | awk -v me="$1" '
    BEGIN { CH = ENVIRON["SD"] "/changes/" }
    {
      i = index($0, ":"); ref = substr($0, 1, i - 1); rest = substr($0, i + 1)
      j = index(rest, ":"); path = substr(rest, 1, j - 1); txt = substr(rest, j + 1)
      sub(/\r$/, "", txt)
      if (ref ":" path != last) { last = ref ":" path; sec = "" }
    }
    txt ~ /^## / { sec = toupper(substr(txt, 4)); next }
    index(path, CH) == 1 && index(path, CH "archive/") != 1 && sec ~ /^ADDED/ && txt ~ /^### REQ-[0-9]+/ {
      c = substr(path, length(CH) + 1); sub(/\/.*/, "", c); if (c == me) next
      sub(/^refs\/(heads|remotes)\//, "", ref)
      match(txt, /REQ-[0-9]+/); printf "R\t%s\t%s\t%s\n", ref, c, substr(txt, RSTART, RLENGTH)
    }'
}

# Records "A change": changes already archived (locally or on the default branch $1) — their
# deltas on old branches are not a collision.
archived_changes() {
  {
    ls -d $SD/changes/archive/*/ 2>/dev/null
    [ -n "$1" ] && git ls-tree --name-only "$1" -- $SD/changes/archive/ 2>/dev/null
  } | awk '{ n = $0; sub(/\/$/, "", n); sub(/.*\//, "", n); sub(/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-/, "", n); printf "A\t%s\n", n }'
}

# Where ai/ lives (context/sdd.md → TRACKED and LOCAL mode): tracked / local / none (not a git repo).
sdd_mode() {
  git check-ignore -q --no-index "$SD/" 2>/dev/null
  rc=$?
  if [ $rc -eq 1 ]; then echo tracked; elif [ $rc -eq 0 ]; then echo local; else echo none; fi
}

need_change() {
  case "$1" in */*|*..*|"") echo "ERROR invalid change name: '$1'"; exit 2 ;; esac
  [ -d "$SD/changes/$1" ] || { err "$SD/changes/$1: no change directory"; finish; }
}

# --- change ---------------------------------------------------------------------------------
cmd_change() {
  name=$1
  dir="$SD/changes/$name"
  need_change "$name"
  for f in proposal.md design.md tasks.md; do
    [ -f "$dir/$f" ] || err "$dir/$f: missing file"
  done
  specs=$(change_specs "$name")
  [ -n "$specs" ] || err "$dir/specs/: no delta spec"

  status=$(meta_field "$dir/proposal.md" Status)
  typ=$(meta_field "$dir/proposal.md" Type)
  case "$status" in
    Draft|Approved|Rejected) info "$dir/proposal.md Status: $status" ;;
    "") [ -f "$dir/proposal.md" ] && err "$dir/proposal.md: no Status field" ;;
    *) err "$dir/proposal.md: Status '$status' — allowed: Draft / Approved / Rejected" ;;
  esac

  # TRACKED mode: from approve on, every artifact of the change is committed (a Draft is not yet).
  if [ "$status" = Approved ] && [ "$(sdd_mode)" = tracked ]; then
    while IFS= read -r f; do
      [ -f "$f" ] || continue
      git ls-files --error-unmatch -- "$f" >/dev/null 2>&1 \
        || err "$f: untracked in TRACKED mode — commit it (/regent:propose Step 4, /regent:verify)"
    done <<EOF
$(printf '%s\n' "$dir/proposal.md" "$dir/design.md" "$dir/tasks.md" "$dir/verification.md")
$specs
EOF
  fi

  delta=$(parse_list D "$specs")
  emit "$(printf '%s\n' "$delta" | awk -v typ="$typ" "$RULES_LIB"'
    $1 == "D" {
      loc = $2 ":" $3; kind = $4; sk = key($5); r = $6; v = $7
      if (kind == "PLACEHOLDER") { printf "ERROR %s template placeholder: %s\n", loc, v; next }
      if (kind == "SEC") {
        if (sk == "") printf "WARN  %s unknown delta section %s (allowed: ADDED, MODIFIED, REMOVED, INVARIANTS, Notes)\n", loc, v
        next
      }
      if (kind == "REQ") {
        nreq++
        if (sk != "ADDED" && sk != "MODIFIED" && sk != "REMOVED") printf "ERROR %s %s outside an ADDED/MODIFIED/REMOVED section\n", loc, r
        if (r in rsec) { printf "ERROR %s %s appears in the delta more than once (also %s)\n", loc, r, rloc[r]; next }
        rsec[r] = sk; rloc[r] = loc; ord[++n] = r; next
      }
      if (kind == "AC") {
        if ((r, v) in seen) printf "ERROR %s %s/%s duplicated\n", loc, r, v
        seen[r, v] = 1; nac[r]++; next
      }
      if (kind == "REASON") { reason[r] = 1; next }
      if (kind == "INV") { ninv++; next }
    }
    END {
      for (i = 1; i <= n; i++) {
        r = ord[i]; s = rsec[r]
        if ((s == "ADDED" || s == "MODIFIED") && nac[r] == 0) printf "ERROR %s %s without AC\n", rloc[r], r
        if (s == "REMOVED" && !(r in reason)) printf "ERROR %s %s in REMOVED without **Reason:**\n", rloc[r], r
      }
      if (typ == "refactor" && ninv == 0) printf "ERROR delta: refactor without INVARIANTS (INV-n)\n"
      if (nreq == 0 && ninv == 0) printf "WARN  delta: no REQ and no INV — the delta is empty\n"
    }')"

  [ -f "$dir/tasks.md" ] || finish
  known=$(parse_list G "$(main_specs)")
  tasks=$(awk "$TASK_AWK" "$dir/tasks.md")
  emit "$(printf '%s\n%s\n%s\n' "$delta" "$known" "$tasks" | awk "$RULES_LIB"'
    $1 == "D" && $4 == "REQ" { k = key($5); known[$6] = 1; if (k == "ADDED" || k == "MODIFIED") live[$6] = 1; next }
    $1 == "D" && $4 == "AC"  { if ($6 in live) acs[++na] = $6 "/" $7; next }
    $1 == "D" && $4 == "SAME" { same[$6 "/" $7] = 1; next }
    $1 == "D" && $4 == "INV" { inv[$7] = 1; next }
    $1 == "G" && $4 == "REQ" { known[$6] = 1; next }
    $1 == "T" {
      loc = $2 ":" $3; st = $4; grp = toupper($5); id = $6; txt = $7
      if (st == "NOBOX") { printf "WARN  %s task without a checkbox: %s\n", loc, txt; next }
      if (st == "BADBOX") printf "WARN  %s unusual checkbox (allowed [ ] and [x]): %s\n", loc, txt
      total++
      if (st == "DONE") done++
      if (id == "") printf "WARN  %s task without a T-NN ID: %s\n", loc, txt
      refs = 0; rest = txt
      while (match(rest, /REQ-[0-9]+(\/AC-[0-9]+(([ \t]*,[ \t]*(AC-)?[0-9]+)|(\.\.(AC-)?[0-9]+))*)?/)) {
        m = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH); refs++
        split(m, part, "/"); r = part[1]
        if (!(r in known)) printf "WARN  %s %s refers to a nonexistent %s\n", loc, id, r
        if (index(m, "/") == 0) whole[r] = 1
        else {
          list = part[2]; gsub(/AC-/, "", list); gsub(/[ \t]/, "", list)
          c = split(list, num, ",")
          for (j = 1; j <= c; j++) {
            if (index(num[j], "..")) { split(num[j], rg, /\.\./); for (q = rg[1] + 0; q <= rg[2] + 0; q++) cov[r "/AC-" q] = 1 }
            else cov[r "/AC-" (num[j] + 0)] = 1
          }
        }
      }
      rest = txt
      while (match(rest, /INV-[0-9]+/)) {
        m = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH); refs++
        if (!(m in inv)) printf "WARN  %s %s refers to a nonexistent %s\n", loc, id, m
      }
      if (refs == 0 && grp !~ /^SETUP/ && txt !~ /no REQ/) printf "WARN  %s %s without a REQ/AC, INV reference (or explicitly: no REQ: reason)\n", loc, id
      if (tolower(txt) !~ /verification:/) printf "WARN  %s %s without verification:\n", loc, id
      # push/MR/merge happen after /regent:verify (Stage 9 writes the MR description), never in /regent:apply
      # non-ASCII bytes (prose in the artifact language) count as letters, not word boundaries: "pr" before one is no word
      lt = " " tolower(txt) " "; gsub(/[^ -~]/, "x", lt)
      if (lt ~ /git push|push (the |a )?(branch|changes|commits)|merge request|pull request|[^a-z0-9](mr|pr)[^a-z0-9]/) printf "WARN  %s %s pushes or opens an MR/PR — that comes after /regent:verify, not in /regent:apply\n", loc, id
      # the branch is a precondition of /regent:apply (Step 2), not a task: it changes no files, so it never gets a commit trace
      if (lt ~ /(create|start) (a |the )?(feature |git |working )?branch|checkout -b|switch -c/) printf "WARN  %s %s creates a branch — that happens before /regent:apply (Step 2), not in a task\n", loc, id
      if (st == "DONE" && txt !~ /commit: [0-9a-f]/) printf "WARN  %s %s checked off without a trace (commit: <hash>) — /regent:apply 4c\n", loc, id
      if (st == "DONE" && txt ~ /(REQ|INV)-[0-9]+/ && txt !~ /tests:/) printf "WARN  %s %s checked off without a tests: mapping — the reviewer will not find the AC test\n", loc, id
    }
    END {
      for (i = 1; i <= na; i++) {
        split(acs[i], p, "/")
        if (!(acs[i] in cov) && !(p[1] in whole) && !(acs[i] in same)) printf "WARN  tasks.md: %s has no task\n", acs[i]
      }
      printf "INFO  tasks.md: %d/%d done\n", done, total
    }')"
  finish
}

# --- preflight --------------------------------------------------------------------------------
cmd_preflight() {
  name=$1
  need_change "$name"
  specs=$(change_specs "$name")
  [ -n "$specs" ] || { err "$SD/changes/$name/specs/: no delta spec"; finish; }
  while IFS= read -r f; do
    if ! grep -qE '^### REQ-[0-9]+' "$f"; then
      info "$f: delta without REQ (INVARIANTS only) — the merge does not change $SD/specs/"
    elif [ ! -f "$SD/specs/$(basename "$f")" ]; then
      info "$f: new main spec $SD/specs/$(basename "$f")"
    fi
  done <<EOF
$specs
EOF
  # Main specs of the default branch and deltas of other branches (without a checkout).
  base=$(default_branch)
  btmp=$(mktemp -d "${TMPDIR:-/tmp}/sdd-base.XXXXXX")
  if [ -n "$base" ]; then
    git ls-tree --name-only "$base" -- $SD/specs/ 2>/dev/null | grep '\.md$' | while IFS= read -r f; do
      git show "$base:$f" > "$btmp/$(basename "$f")" 2>/dev/null
    done
  fi
  recs=$(parse_list D "$specs"; parse_list M "$(main_specs)"; parse_list O "$(other_deltas "$name")"
    parse_list B "$(ls "$btmp"/*.md 2>/dev/null)"; ref_added "$name"; archived_changes "$base")
  rm -rf "$btmp"
  emit "$(printf '%s\n' "$recs" | awk -v base="$base" "$RULES_LIB"'
    $1 == "M" && $4 == "REQ" {
      d = dom($2)
      if ($6 in mdom) printf "ERROR %s:%s %s also appears in " S "/specs/%s.md — duplicate number\n", $2, $3, $6, mdom[$6]
      mreq[d, $6] = 1; mdom[$6] = d; mtitle[d, $6] = $7; next
    }
    $1 == "B" && $4 == "REQ" { bdom[$6] = dom($2); next }
    $1 == "R" { if (!($4 in rchg)) { rchg[$4] = $3; rref[$4] = $2 }; next }
    $1 == "A" { arch[$2] = 1; next }
    $1 == "M" && $4 == "AC"  { d = dom($2); macl[d, $6] = macl[d, $6] " " $7; next }
    $1 == "O" && $4 == "REQ" { osec[$6] = key($5); ofile[$6] = $2; next }
    $1 == "D" && $4 == "REQ" { r = $6; dsec[r] = key($5); ddom[r] = dom($2); dloc[r] = $2 ":" $3; dtitle[r] = $7; ord[++n] = r; next }
    $1 == "D" && $4 == "AC"   { dac[$6, $7] = 1; next }
    $1 == "D" && $4 == "DROP" { ddrop[$6, $7] = 1; next }
    END {
      for (i = 1; i <= n; i++) {
        r = ord[i]; s = dsec[r]; d = ddom[r]; loc = dloc[r]
        if (s == "ADDED") {
          if (r in mdom) printf "ERROR %s %s (ADDED) already exists in " S "/specs/%s.md — number collision, take next-req\n", loc, r, mdom[r]
          else if ((r in osec) && osec[r] == "ADDED") printf "ERROR %s %s (ADDED) is also added by active change %s — number collision\n", loc, r, ofile[r]
          else if (r in bdom) printf "ERROR %s %s (ADDED) is already in %s:" S "/specs/%s.md — collision with the default branch, sdd-check renumber\n", loc, r, base, bdom[r]
          else if ((r in rchg) && !(rchg[r] in arch)) printf "WARN  %s %s (ADDED) is also added by change %s on branch %s — whoever archives second runs sdd-check renumber\n", loc, r, rchg[r], rref[r]
          continue
        }
        if (s != "MODIFIED" && s != "REMOVED") continue
        if (!((d, r) in mreq)) {
          if (r in mdom) printf "ERROR %s %s is in " S "/specs/%s.md, but the delta is for domain %s\n", loc, r, mdom[r], d
          else printf "ERROR %s %s (%s) does not exist in " S "/specs/%s.md — describe unspecified behavior as ADDED\n", loc, r, s, d
          continue
        }
        if (s == "MODIFIED") {
          c = split(macl[d, r], al, " ")
          for (j = 1; j <= c; j++) {
            a = al[j]
            if (a != "" && !((r, a) in dac) && !((r, a) in ddrop))
              printf "ERROR %s %s/%s is in the main spec but neither in the MODIFIED block nor in Removed AC — it would vanish on merge\n", loc, r, a
          }
          if (dtitle[r] != mtitle[d, r]) printf "INFO  %s %s is renamed: %s -> %s\n", loc, r, mtitle[d, r], dtitle[r]
        }
        if ((r in osec) && (osec[r] == "MODIFIED" || osec[r] == "REMOVED"))
          printf "WARN  %s %s is also changed by active change %s — the second archive needs a refreshed block\n", loc, r, ofile[r]
      }
    }')"
  finish
}

# --- postmerge --------------------------------------------------------------------------------
cmd_postmerge() {
  name=$1
  need_change "$name"
  specs=$(change_specs "$name")
  [ -n "$specs" ] || { err "$SD/changes/$name/specs/: no delta spec"; finish; }
  recs=$(parse_list D "$specs"; parse_list M "$(main_specs)")
  emit "$(printf '%s\n' "$recs" | awk "$RULES_LIB"'
    $1 == "M" {
      loc = $2 ":" $3; d = dom($2)
      if ($4 == "SEC" && key($5) ~ /^(ADDED|MODIFIED|REMOVED|INVARIANTS)$/) printf "ERROR %s delta heading ## %s in the main spec\n", loc, $7
      else if ($4 == "WAS") printf "ERROR %s Was: line in the main spec — that is delta format\n", loc
      else if ($4 == "DROP") printf "ERROR %s Removed AC line in the main spec — that is delta format\n", loc
      else if ($4 == "SAME") printf "ERROR %s (unchanged) marker in the main spec — that is delta format\n", loc
      else if ($4 == "PLACEHOLDER") printf "ERROR %s template placeholder: %s\n", loc, $7
      else if ($4 == "REQ") {
        if ($6 in gdom) printf "ERROR %s %s also appears in " S "/specs/%s.md\n", loc, $6, gdom[$6]
        gdom[$6] = d; mreq[d, $6] = 1
      }
      else if ($4 == "AC") { mac[d, $6, $7] = 1; macl[d, $6] = macl[d, $6] " " $7 }
      next
    }
    $1 == "D" && $4 == "REQ" { r = $6; dsec[r] = key($5); ddom[r] = dom($2); ord[++n] = r; next }
    $1 == "D" && $4 == "AC"  { dac[$6, $7] = 1; dacl[$6] = dacl[$6] " " $7; next }
    END {
      for (i = 1; i <= n; i++) {
        r = ord[i]; s = dsec[r]; d = ddom[r]; f = S "/specs/" d ".md"
        if (s == "REMOVED") { if ((d, r) in mreq) printf "ERROR %s %s (REMOVED) is still in the main spec\n", f, r; continue }
        if (s != "ADDED" && s != "MODIFIED") continue
        if (!((d, r) in mreq)) { printf "ERROR %s %s (%s) did not reach the main spec\n", f, r, s; continue }
        c = split(dacl[r], al, " ")
        for (j = 1; j <= c; j++) if (al[j] != "" && !((d, r, al[j]) in mac)) printf "ERROR %s %s/%s from the delta missing in the main spec\n", f, r, al[j]
        c = split(macl[d, r], al, " ")
        for (j = 1; j <= c; j++) if (al[j] != "" && !((r, al[j]) in dac)) printf "ERROR %s %s/%s in the main spec but not in the delta block\n", f, r, al[j]
      }
    }')"
  finish
}

# --- drift ------------------------------------------------------------------------------------
# Files under the pathspecs whose working-tree content differs from commit $1 — what `git diff --name-only $1`
# lists, without its index refresh: that rewrites .git/index under index.lock, and the dashboard hooks run
# drift in the background while an agent commits. Candidates come from lock-free commands (a tree-to-tree
# diff, `status` without optional locks); each one is confirmed by comparing blob hashes — all candidates in
# two git processes (`cat-file --batch-check` for the verified commit, `hash-object --stdin-paths` for the
# working tree), not two per file: a change compared over the whole repo has hundreds of candidates.
changed_since() {
  h=$1; shift
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
  # paths from both commands are relative to the repo root; -z keeps spaces and non-ASCII names unquoted
  cands=$( { git diff -z --name-only "$h" HEAD -- "$@"
             git --no-optional-locks status -z --porcelain --untracked-files=no --no-renames -- "$@" \
               | tr '\0' '\n' | cut -c4- | tr '\n' '\0'
           } 2>/dev/null | tr '\0' '\n' | sort -u | sed '/^$/d' )
  [ -n "$cands" ] || return 0
  cnl='
'
  ctab=$(printf '\t')
  nc=0; here=""; nh=0
  while IFS= read -r f; do
    nc=$((nc + 1))
    [ -f "$top/$f" ] && { here="$here$f$cnl"; nh=$((nh + 1)); }
  done <<EOF_CANDS
$cands
EOF_CANDS
  # the id of every candidate in the verified commit: "<id>", or "<name> missing"
  olds=$(printf '%s\n' "$cands" | while IFS= read -r f; do printf '%s:%s\n' "$h" "$f"; done \
    | git cat-file --batch-check='%(objectname)' 2>/dev/null)
  # the blob id of every candidate that is a file on disk, under the current filters
  news=""
  [ $nh -eq 0 ] || news=$(printf '%s' "$here" | ( cd "$top" && git hash-object --stdin-paths 2>/dev/null ))
  # an answer per line, or the batch stopped on a path (an unreadable file): then one file at a time
  if [ "$(printf '%s\n' "$olds" | grep -c '')" -ne $nc ] \
    || { [ $nh -gt 0 ] && [ "$(printf '%s\n' "$news" | grep -c '')" -ne $nh ]; }; then
    changed_since_each "$h"
    return 0
  fi
  # a submodule entry has an id in the commit and no object in this repo: cat-file calls it missing
  links=""
  case "$olds$cnl" in *" missing$cnl"*)
    links=$cnl$(git ls-tree -r -z "$h" 2>/dev/null | tr '\0' '\n' | sed -n "s/^160000 commit //p")$cnl ;;
  esac
  while IFS= read -r f; do
    IFS= read -r old <&3
    case "$old" in
      *" missing")
        old=""
        case "$links" in *"$ctab$f$cnl"*) old=${links%%"$ctab$f$cnl"*}; old=${old##*"$cnl"} ;; esac ;;
    esac
    new=""
    [ -f "$top/$f" ] && IFS= read -r new <&4
    [ "$old" = "$new" ] || printf '%s\n' "$f"
  done 3<<EOF_OLDS 4<<EOF_NEWS <<EOF_CANDS
$olds
EOF_OLDS
$news
EOF_NEWS
$cands
EOF_CANDS
}

# The same answer with two git processes per candidate ($cands, $top of changed_since).
changed_since_each() {
  printf '%s\n' "$cands" | while IFS= read -r f; do
    [ -n "$f" ] || continue
    old=$(git rev-parse -q --verify "$1:$f" 2>/dev/null)
    new=""
    [ -f "$top/$f" ] && new=$(cd "$top" && git hash-object --path="$f" -- "$f" 2>/dev/null)
    [ "$old" = "$new" ] || printf '%s\n' "$f"
  done
}

# Verdict PASS while a table row still carries a blocking marker (🔴 / ❌). Rows are keyed by their
# first cell and the LAST occurrence wins, so a re-verify table overrides the earlier round's row.
verdict_blockers() {
  case "$(meta_field "$1" Verdict)" in PASS*) ;; *) return 0 ;; esac
  awk -v f="$1" '
    { line = $0; sub(/\r$/, "", line) }
    line !~ /^\|/ || line ~ /^\|[ \t:|-]*$/ { next }
    { k = line; sub(/^\|[ \t]*/, "", k); sub(/[ \t]*\|.*$/, "", k)
      if (!(k in row)) ord[++n] = k
      row[k] = line; at[k] = NR }
    END { for (i = 1; i <= n; i++) { k = ord[i]
      if (row[k] ~ /🔴|❌/) printf "ERROR %s:%d: Verdict PASS but row \"%s\" has a blocking marker (🔴/❌) — not fixed: set Verdict: FAIL; fixed: repeat the row with its new status in the latest Re-verify section\n", f, at[k], k } }
  ' "$1"
}

cmd_drift() {
  name=$1
  need_change "$name"
  dir="$SD/changes/$name"
  vf="$dir/verification.md"
  [ -f "$vf" ] || { err "$vf: missing file"; finish; }
  emit "$(verdict_blockers "$vf")"
  h=$(meta_field "$vf" "Commit HEAD")
  [ -n "$h" ] || { err "$vf: no Commit HEAD field"; finish; }
  git rev-parse -q --verify "$h^{commit}" >/dev/null 2>&1 \
    || { warn "$vf: commit $h not available locally — cannot compare"; finish; }
  paths=$(affected_paths "$dir/design.md")
  set -f
  if [ -n "$paths" ]; then
    # shellcheck disable=SC2086
    changed=$(changed_since "$h" $paths)
    rc=$?
  else
    info "$dir/design.md: no paths in Affected Files — comparing the whole repo except $SD/"
    changed=$(changed_since "$h" . ':(exclude)'"$SD")
    rc=$?
  fi
  set +f
  [ $rc -eq 0 ] || { warn "git diff from $h failed — cannot compare"; finish; }
  if [ -n "$changed" ]; then
    while IFS= read -r f; do warn "$f changed since verification ($h)"; done <<EOF
$changed
EOF
  else
    info "change files unchanged since verification ($h)"
  fi
  finish
}

# --- drift-key --------------------------------------------------------------------------------
# The inputs of the "changed since verification" lines of `drift`, for a caller that caches them
# (scripts/dashboard.sh): while the key and the files of the change stay the same, drift gives the same lines.
#   drift-key <name>  the verified commit, the pathspecs, the tree diff from that commit to HEAD (blob ids), and
#                     the state of the working tree under the pathspecs — "nocompare" when drift cannot compare
#                     (nothing to cache). A line "gone <path>" (relative to the repo root): a file deleted
#                     since the verified commit — drift reads that path on disk even when it is untracked
#                     there, which only this key covers: the repo-wide key below stands for the change
#                     only while no such path exists on disk.
#   drift-key         the whole repo: its root, HEAD and the state of the working tree — one call for every change.
# The working tree as drift sees it: `status` lines (tracked files only, no index refresh), the listed files
# that exist ($1: more paths, one per line) and their blob ids under the current filters.
tree_state() {
  more=$1; shift
  st=$(git --no-optional-locks status -z --porcelain --untracked-files=no --no-renames -- "$@" 2>/dev/null | tr '\0' '\n')
  [ -n "$st$more" ] || return 0
  printf '%s\n' "$st"
  here=$( { printf '%s\n' "$st" | cut -c4-; printf '%s\n' "$more"; } | sort -u \
    | ( cd "$top" && while IFS= read -r f; do [ -n "$f" ] && [ -f "$f" ] && printf '%s\n' "$f"; done ) )
  [ -n "$here" ] || return 0
  printf '%s\n' "$here"
  printf '%s\n' "$here" | ( cd "$top" && git hash-object --stdin-paths 2>/dev/null )
}

cmd_drift_key() {
  name=$1
  top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo nocompare; exit 0; }
  if [ -z "$name" ]; then
    echo "top $top"
    echo "head $(git rev-parse -q --verify HEAD 2>/dev/null)"
    tree_state ""
    exit 0
  fi
  need_change "$name"
  dir="$SD/changes/$name"
  h=$(meta_field "$dir/verification.md" "Commit HEAD")
  full=""
  [ -n "$h" ] && full=$(git rev-parse -q --verify "$h^{commit}" 2>/dev/null)
  [ -n "$full" ] || { echo nocompare; exit 0; }
  paths=$(affected_paths "$dir/design.md")
  echo "commit $full"
  printf '%s\n' "$paths"
  [ -n "$paths" ] || paths=". :(exclude)$SD"
  set -f
  # shellcheck disable=SC2086
  raw=$(git diff -z --raw --no-abbrev --no-renames "$full" HEAD -- $paths 2>/dev/null | tr '\0' '\n')
  printf '%s\n' "$raw"
  gone=$(printf '%s\n' "$raw" | awk '/^:/ { d = ($5 == "D"); next } d')
  # shellcheck disable=SC2086
  tree_state "$gone" $paths
  set +f
  [ -n "$gone" ] && printf '%s\n' "$gone" | sed 's/^/gone /'
  exit 0
}

# --- overlap ----------------------------------------------------------------------------------
# Pairs of active changes that touch the same thing, one WARN line per change and other change:
#   WARN  ai/changes/<a>: overlaps <b> — REQ-012, src/auth/login.ts
# A REQ or INV number in the same domain (delta file): both deltas name the REQ under ADDED, MODIFIED or
# REMOVED, or both list the INV under INVARIANTS — one item per domain, "INV-1…3/5 in <domain>". A line
# reference after a path (`src/x.ts:57`) is dropped.
# A path of "Affected Files" (affected_paths), compared as text — no file has to exist yet:
#   the same path; a directory and a path or pattern under it; a pattern with * or ? and a path it matches,
#   as a git pathspec does — * and ? also match a "/" (a bare file name stands for "*/name", so `login.ts`
#   meets `src/auth/login.ts`). Two different patterns, and a pattern against a directory it does not lie
#   under, are not compared: what they share depends on the files on disk.
# The line names the narrower of the two paths.
# The records cmd_overlap compares: C change | P change pathspec | D … (parse: the deltas of every active change).
# A function of its own: bash 3.2 does not parse `case` inside $( … ).
overlap_records() {
  for d in $SD/changes/*/; do
    d=${d%/}; n=${d##*/}
    [ -d "$d" ] && [ "$n" != archive ] || continue
    printf 'C\t%s\n' "$n"
    affected_paths "$d/design.md" | while IFS= read -r p; do printf 'P\t%s\t%s\n' "$n" "$p"; done
  done
  set --
  for f in $SD/changes/*/specs/*.md; do
    [ -f "$f" ] || continue
    case "$f" in $SD/changes/archive/*) continue ;; esac
    set -- "$@" "$f"
  done
  parse D "$@"
}

cmd_overlap() {
  recs=$(overlap_records)
  emit "$(printf '%s\n' "$recs" | awk -F'\t' '
    BEGIN { S = ENVIRON["SD"] }
    function add(a, b, item) {
      if ((a, b, item) in seen) return
      seen[a, b, item] = 1
      # the test before the assignment: mawk creates items[a, b] (the left side) before it reads the right
      if ((a, b) in items) items[a, b] = items[a, b] ", " item
      else items[a, b] = item
    }
    function isdir(p) { return p ~ /\/$/ }
    function isglob(p) { return p ~ /[*?]/ }
    function show(p) { return (substr(p, 1, 2) == "*/" && substr(p, 3) !~ /[*?\/]/) ? substr(p, 3) : p }
    # git pathspec style: * and ? also match a "/"
    function globre(g,   re, i, c) {
      re = "^"
      for (i = 1; i <= length(g); i++) {
        c = substr(g, i, 1)
        if (c == "*") re = re ".*"
        else if (c == "?") re = re "."
        else if (c == "\\") re = re "\\\\"
        else if (c == "^") re = re "\\^"
        else if (c ~ /[A-Za-z0-9_\/-]/) re = re c
        else re = re "[" c "]"
      }
      return re "$"
    }
    # what two paths share: "" = nothing that can be told from the text
    function shared(p, q,   a, b) {
      if (p == q) return show(p)
      a = p; sub(/\/$/, "", a); b = q; sub(/\/$/, "", b)
      if (!isglob(p) && index(q, a "/") == 1) return q
      if (!isglob(q) && index(p, b "/") == 1) return p
      if (a == b) return isdir(p) ? q : p
      if (isglob(p) && !isglob(q) && !isdir(q) && q ~ globre(p)) return q
      if (isglob(q) && !isglob(p) && !isdir(p) && p ~ globre(q)) return p
      return ""
    }
    $1 == "C" { name[++nc] = $2; next }
    # the INV numbers both changes list in a domain, in one item: "INV-1…3/5 in auth"
    function invs(list, dom,   v, n, i, j, t, o, st) {
      n = split(list, v, " ")
      for (i = 2; i <= n; i++) for (j = i; j > 1 && v[j - 1] + 0 > v[j] + 0; j--) { t = v[j]; v[j] = v[j - 1]; v[j - 1] = t }
      o = ""
      for (i = 1; i <= n; i++) {
        st = v[i]
        while (i < n && v[i + 1] + 0 == v[i] + 1) i++
        o = o (o == "" ? "" : "/") (st == v[i] ? st : st "…" v[i])
      }
      return "INV-" o " in " dom
    }
    # a line reference after a path ("src/x.ts:57,69") is not part of it
    $1 == "P" { sub(/^\.\//, "", $3); sub(/:[0-9][0-9,-]*$/, "", $3); if ($3 != "") { np[$2]++; path[$2, np[$2]] = $3 } next }
    # a REQ under ADDED, MODIFIED or REMOVED, an INV of INVARIANTS — keyed by the domain (the delta file name)
    $1 == "D" && ($4 == "REQ" || $4 == "INV") {
      c = substr($2, length(S) + 10); sub(/\/.*/, "", c); sn = split($2, seg, "/"); dom = seg[sn]; sub(/\.md$/, "", dom)
      if ($4 == "REQ") { if (toupper($5) !~ /^(ADDED|MODIFIED|REMOVED)/) next; id = $6 }
      else id = $7
      if (id !~ /^(REQ|INV)-[0-9]+$/ || (c, dom, id) in hasid) next
      hasid[c, dom, id] = 1; nr[c]++; rdom[c, nr[c]] = dom; rid[c, nr[c]] = id
    }
    END {
      for (i = 1; i <= nc; i++) for (j = 1; j <= nc; j++) {
        a = name[i]; b = name[j]
        if (i == j) continue
        nd = 0; split("", inv)
        for (k = 1; k <= nr[a]; k++) {
          if (!((b, rdom[a, k], rid[a, k]) in hasid)) continue
          if (rid[a, k] ~ /^REQ/) { add(a, b, rid[a, k]); continue }
          if (!(rdom[a, k] in inv)) { dord[++nd] = rdom[a, k]; inv[rdom[a, k]] = "" }
          inv[rdom[a, k]] = inv[rdom[a, k]] " " substr(rid[a, k], 5)
        }
        for (k = 1; k <= nd; k++) add(a, b, invs(inv[dord[k]], dord[k]))
        for (k = 1; k <= np[a]; k++) for (l = 1; l <= np[b]; l++) {
          s = shared(path[a, k], path[b, l])
          if (s != "") add(a, b, s)
        }
        if ((a, b) in items) printf "WARN  " S "/changes/%s: overlaps %s — %s\n", a, b, items[a, b]
      }
    }')"
  [ $warnings -gt 0 ] || info "no two active changes share a path of Affected Files or a REQ / INV of a domain"
  finish
}

# --- diff -------------------------------------------------------------------------------------
TEST_RE='(^|/)(tests?|__tests__|e2e|specs?)/|\.(test|spec)\.[A-Za-z0-9]+$|_test\.[A-Za-z0-9]+$|(^|/)test_[^/]+$'
ASSERT_RE='expect\(|assert|should[.(]|verify\('   # assertion entry points — a matcher (.toBe) is the same assertion
SKIP_RE='(^|[^A-Za-z0-9_])(it|describe|test|context)\.(skip|only|todo)\(|(^|[^A-Za-z0-9_])[xf](it|describe|test)\(|@Disabled|@Ignore|pytest\.mark\.(skip|xfail)|t\.Skip\(|\.skip\('

# Reads `git diff --name-status` lines from stdin; prints WARN for removed tests and tests
# with fewer assertions. A separate function: bash 3.2 does not parse `case` inside $( … ).
test_integrity() {
  base=$1
  while IFS="$(printf '\t')" read -r st p1 p2; do
    [ -n "$st" ] || continue
    p=$p1
    case "$st" in (R*|C*) p=$p2 ;; esac
    printf '%s\n' "$p" | grep -qE "$TEST_RE" || continue
    case "$st" in
      (D) echo "WARN  $p test file removed" ;;
      (M)
        # count occurrences, not lines — several assertions in one line are several assertions
        old=$(git show "$base:$p" 2>/dev/null | grep -oE "$ASSERT_RE" | wc -l | tr -d ' ')
        new=$(grep -oE "$ASSERT_RE" "$p" 2>/dev/null | wc -l | tr -d ' ')
        [ "${new:-0}" -lt "${old:-0}" ] && echo "WARN  $p fewer assertions than in the base ($old -> $new)"
        ;;
    esac
  done
  return 0
}

# outside_affected <paths of Affected Files>: the paths on stdin that none of them covers (itself, its directory, a pattern)
outside_affected() {
  TOKS=$1 awk '
    BEGIN { n = split(ENVIRON["TOKS"], t, "\n") }
    {
      ok = 0
      for (i = 1; i <= n && !ok; i++) {
        tk = t[i]
        if (tk == "") continue
        if (tk ~ /\*/) { re = tk; gsub(/\./, "\\.", re); gsub(/\*/, ".*", re); if ($0 ~ ("^" re "$")) ok = 1; continue }
        if ($0 == tk) ok = 1
        else if (index($0, tk) == 1 && (substr(tk, length(tk)) == "/" || substr($0, length(tk) + 1, 1) == "/")) ok = 1
      }
      if (!ok && $0 != "") print
    }'
}

cmd_diff() {
  name=$1
  base=${2:-}
  need_change "$name"
  dir="$SD/changes/$name"
  # Base: the parent of the cycle's oldest commit — the older of the first one touching the change
  # directory (TRACKED) and the oldest recorded in tasks.md as "commit: <hash>" (the only source in
  # LOCAL mode); otherwise merge-base. Both count: in TRACKED mode the first commit touching the
  # directory can be the trace commit of T-01, made after T-01's code commit.
  if [ -z "$base" ]; then
    oldest=$(git log --format=%H -- "$dir" 2>/dev/null | tail -1)
    src="parent of the first commit touching $dir"
    rec=$(oldest_recorded "$dir/tasks.md")
    if [ -n "$rec" ] && [ "$rec" != "$oldest" ]; then
      if [ -z "$oldest" ] || git merge-base --is-ancestor "$rec" "$oldest" 2>/dev/null; then
        use_rec=1
      elif git merge-base --is-ancestor "$oldest" "$rec" 2>/dev/null; then
        use_rec=0
      else
        # unrelated histories (e.g. after a rebase) — the commit date decides
        [ "$(git log -1 --format=%ct "$rec")" -lt "$(git log -1 --format=%ct "$oldest")" ] && use_rec=1 || use_rec=0
      fi
      if [ "$use_rec" -eq 1 ]; then
        oldest=$rec
        src="parent of the oldest commit from tasks.md"
      fi
    fi
    if [ -n "$oldest" ] && git rev-parse -q --verify "$oldest^" >/dev/null 2>&1; then
      base="$oldest^"
      info "base: $src"
    else
      db=$(default_branch)
      if [ -n "$db" ]; then
        base=$(git merge-base HEAD "$db" 2>/dev/null)
        [ -n "$base" ] && info "base: merge-base of HEAD with $db"
      fi
    fi
  fi
  [ -n "$base" ] || { err "no comparison base — pass it explicitly: diff $name <commit>"; finish; }
  git rev-parse -q --verify "$base^{commit}" >/dev/null 2>&1 || { err "base $base does not exist in the repo"; finish; }
  info "comparison base: $base"

  ns=$(git diff --name-status -M "$base" -- . ':(exclude)'"$SD" 2>/dev/null)
  # merges of the base branch since the comparison base (autopilot's sync, or by hand): the base's own files and its
  # removed tests are not this change's — only the branch's own files count: its first-parent commits (a merge
  # contributes what its resolution changed — the combined diff), the uncommitted and the untracked files
  merges=$(git rev-list --first-parent --merges "$base..HEAD" 2>/dev/null | wc -l | tr -d ' ')
  if [ "${merges:-0}" -gt 0 ]; then
    own=$({ git -c core.quotepath=off log --first-parent --format= --name-only --cc --no-renames "$base..HEAD"
            git -c core.quotepath=off diff --name-only HEAD
            git -c core.quotepath=off ls-files --others --exclude-standard; } 2>/dev/null | awk 'NF' | sort -u)
    ns=$(printf '%s\n' "$ns" | OWN="$own" awk -F'\t' '
      BEGIN { n = split(ENVIRON["OWN"], a, "\n"); for (i = 1; i <= n; i++) o[a[i]] = 1 }
      $1 != "" && (($2 in o) || ($3 != "" && ($3 in o)))')
    info "base merges: $merges since the comparison base — files only the merged side changed are left out"
  fi
  res=$(printf '%s\n' "$ns" | test_integrity "$base")
  emit "$res"

  # Regexes are passed via ENVIRON — awk -v interprets escape sequences (\( \.).
  tests=$(printf '%s\n' "$ns" | RE="$TEST_RE" awk -F'\t' '$1 != "D" { p = ($1 ~ /^[RC]/) ? $3 : $2; if (p ~ ENVIRON["RE"]) print p }')
  nontest=$(printf '%s\n' "$ns" | RE="$TEST_RE" awk -F'\t' '$1 != "D" && $1 != "" { p = ($1 ~ /^[RC]/) ? $3 : $2; if (p !~ ENVIRON["RE"]) print p }')

  if [ -n "$tests" ]; then
    set -f
    # shellcheck disable=SC2086
    emit "$(git diff -U0 "$base" -- $tests 2>/dev/null | RE="$SKIP_RE" awk '
      /^\+\+\+ / { f = substr($0, 7); next }
      /^\+/ { l = substr($0, 2); if (l ~ ENVIRON["RE"]) { sub(/^[ \t]+/, "", l); printf "WARN  %s test skip marker added: %s\n", f, l } }')"
    set +f
  fi

  paths=$(affected_paths "$dir/design.md")
  if [ -z "$paths" ]; then
    info "$dir/design.md: no paths in Affected Files — skipping the scope comparison"
  elif [ -n "$nontest" ]; then
    printf '%s\n' "$nontest" | outside_affected "$paths" | sed 's/^/INFO  /; s/$/ outside Affected Files (possibly unrequested)/'
    while IFS= read -r tk; do
      case "$tk" in ''|*'*'*) continue ;; esac
      [ -e "$tk" ] || info "$tk from Affected Files does not exist"
    done <<EOF
$paths
EOF
  fi
  finish
}

# --- recheck ----------------------------------------------------------------------------------
# What a repeated /regent:verify has to look at: the files changed since the Commit HEAD of the last round, and whether a
# review of that diff is enough ("scope: narrow") or every stage runs again ("scope: full" with the reasons).
RECHECK_FILES=12    # a fix round larger than this is a new implementation: full
RECHECK_LINES=300
DOC_RE='\.(md|mdx|txt|rst|adoc)$'

# The last status of the Security Review row over the rounds of $1 (a re-verify table overrides an earlier one).
security_status() {
  awk -F '|' '
    function trim(s) { gsub(/[*`]/, "", s); sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    /^[ \t]*\|/ && NF >= 4 && trim($3) == "Security Review" { st = trim($4) }
    END { print st }' "$1"
}

cmd_recheck() {
  name=$1
  need_change "$name"
  dir="$SD/changes/$name"
  vf="$dir/verification.md"
  [ -f "$vf" ] || { info "scope: full — no $vf: the first round"; info "security: run"; finish; }
  full=""
  why() { full="$full${full:+; }$1"; }
  h=$(meta_field "$vf" "Commit HEAD")
  if [ -z "$h" ]; then why "$vf has no Commit HEAD"
  elif ! git rev-parse -q --verify "$h^{commit}" >/dev/null 2>&1; then why "commit $h of the last round is not available"
  elif ! git merge-base --is-ancestor "$h" HEAD 2>/dev/null; then why "commit $h of the last round is not in this branch"
  fi
  files=""; code=""
  if [ -z "$full" ]; then
    files=$(changed_since "$h" . ':(exclude)'"$SD") || why "git diff from $h failed"
    nf=$(printf '%s\n' "$files" | awk 'NF { n++ } END { print n + 0 }')
    nl=$(git diff --numstat "$h" -- . ':(exclude)'"$SD" 2>/dev/null | awk '{ n += $1 + $2 } END { print n + 0 }')
    info "last round: $h ($(meta_field "$vf" Verdict)) — since then files: $nf, lines: $nl"
    while IFS= read -r f; do [ -z "$f" ] || info "changed: $f"; done <<EOF
$files
EOF
    [ "$(git rev-list --merges "$h..HEAD" 2>/dev/null | wc -l | tr -d ' ')" -eq 0 ] || why "another branch was merged in"
    # the contract of the change: by content where git has it, by time where it does not (LOCAL mode)
    spec=$( { changed_since "$h" "$dir/specs" "$dir/design.md"
              for f in $(change_specs "$name") "$dir/design.md"; do
                [ -f "$f" ] && ! git cat-file -e "$h:./$f" 2>/dev/null || continue
                { [ "$(sdd_mode)" = tracked ] || [ -n "$(find "$f" -newer "$vf" 2>/dev/null)" ]; } && printf '%s\n' "$f"
              done; } | sort -u | awk 'NF { s = s (s == "" ? "" : ", ") $0 } END { print s }')
    [ -z "$spec" ] || why "the contract changed: $spec"
    [ "$nf" -le $RECHECK_FILES ] && [ "$nl" -le $RECHECK_LINES ] || why "a large diff (over $RECHECK_FILES files or $RECHECK_LINES lines)"
    code=$(printf '%s\n' "$files" | RE="$TEST_RE" DOC="$DOC_RE" awk 'NF && $0 !~ ENVIRON["RE"] && $0 !~ ENVIRON["DOC"]')
    if [ -n "$files" ]; then
      paths=$(affected_paths "$dir/design.md")
      if [ -z "$paths" ]; then why "$dir/design.md has no paths in Affected Files"
      else
        out=$(printf '%s\n' "$files" | RE="$TEST_RE" awk 'NF && $0 !~ ENVIRON["RE"]' | outside_affected "$paths" | awk '{ s = s (NR > 1 ? ", " : "") $0 } END { print s }')
        [ -z "$out" ] || why "outside Affected Files: $out"
      fi
    fi
  fi
  if [ -n "$full" ]; then info "scope: full — $full"
  elif [ -z "$files" ]; then info "scope: narrow — no file changed since $h"
  else info "scope: narrow — review git diff $h"
  fi
  st=$(security_status "$vf")
  case "$st" in
    *🔴*|*❌*|*⚠*|*N/A*|*n/a*|'') green=0 ;;
    *✅*|*PASS*) green=1 ;;
    *) green=0 ;;
  esac
  if [ -n "$full" ]; then info "security: run — the scope is full"
  elif [ $green -eq 0 ]; then info "security: run — its last status is not green: ${st:-no Security Review row}"
  elif [ -n "$code" ]; then info "security: run — code changed: $(printf '%s\n' "$code" | awk '{ s = s (NR > 1 ? ", " : "") $0 } END { print s }')"
  else info "security: keep — its last status is \"$st\", and no code changed since"
  fi
  finish
}

# --- next-req ---------------------------------------------------------------------------------
cmd_next_req() {
  next_req_value
  exit 0
}

# --- renumber ---------------------------------------------------------------------------------
# The only mode that writes: the number from /regent:propose is provisional — on a collision (another
# branch took it first) the change gets a new one. Numbers do not reach the code, so the change's files suffice.
cmd_renumber() {
  name=$1
  old=$2
  new=${3:-}
  need_change "$name"
  printf '%s' "$old" | grep -qE '^REQ-[0-9]+$' || { echo "ERROR invalid number: '$old' (expected REQ-NNN)"; exit 2; }
  if [ -n "$new" ]; then
    printf '%s' "$new" | grep -qE '^REQ-[0-9]+$' || { echo "ERROR invalid number: '$new'"; exit 2; }
  fi
  specs=$(change_specs "$name")
  sec=$(parse_list D "$specs" | awk -F'\t' -v r="$old" "$RULES_LIB"'$4 == "REQ" && $6 == r { print key($5); exit }')
  [ "$sec" = ADDED ] || { err "$SD/changes/$name/specs/: $old is not in ADDED — only a new requirement can be renumbered"; finish; }
  if [ -z "$new" ]; then
    new=$(next_req_value)
  elif used_req_numbers | grep -qx "$(printf '%s' "$new" | sed 's/^REQ-0*//; s/^$/0/')"; then
    err "$new is taken — omit the argument and the script takes next-req"; finish
  fi
  find "$SD/changes/$name" -type f -name '*.md' | sort | while IFS= read -r f; do
    n=$(grep -oE "$old([^0-9]|\$)" "$f" | wc -l | tr -d ' ')
    [ "$n" -gt 0 ] || continue
    sed -E "s/$old([^0-9]|\$)/$new\\1/g" "$f" > "$f.renumber" && mv "$f.renumber" "$f"
    echo "INFO  $f: $old -> $new ($n)"
  done
  finish
}

# --- status -----------------------------------------------------------------------------------
# The plugin version that runs this script: plugin.json next to it.
plugin_version() {
  sed -n 's/.*"version"[ \t]*:[ \t]*"\([^"]*\)".*/\1/p' "$(dirname "$0")/../.claude-plugin/plugin.json" 2>/dev/null | head -1
}


# 0 when version $1 is older than $2, compared as numbers per dot-separated part.
version_older() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    na = split(a, x, "."); nb = split(b, y, "."); n = na > nb ? na : nb
    for (i = 1; i <= n; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 }
    exit 1 }'
}

version_line() {
  [ -f "$CONF_LIB" ] || { err "$CONF_LIB: missing — the plugin install is incomplete, reinstall it; .claude/regent.conf not read"; return 0; }
  pv=$(plugin_version)
  rv=$(conf_value version)
  log="$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)/CHANGELOG.md"
  ack="read the plugin's $log, apply its migration notes, then set version=${pv:-<plugin version>} in .claude/regent.conf"
  [ "$(sdd_mode)" = tracked ] && ack="$ack and commit it"
  if [ -z "$rv" ]; then
    info "Regent version: not recorded in .claude/regent.conf (plugin ${pv:-unknown}) — $ack"
  elif [ -z "$pv" ]; then
    info "Regent version: $rv (.claude/regent.conf), plugin unknown"
  elif version_older "$rv" "$pv"; then
    info "Regent version: $rv (.claude/regent.conf), plugin $pv — artifacts may use older formats: $ack"
  elif version_older "$pv" "$rv"; then
    warn "Regent version: $rv (.claude/regent.conf), plugin $pv — this plugin is older than the project expects; update it: claude plugin marketplace update regent && claude plugin update regent@regent"
  else
    info "Regent version: $rv (.claude/regent.conf), plugin $pv"
  fi
  # the SDD directory and the language: .claude/regent.conf, else the user's plugin option, else the default
  # (lib/regent-conf.sh) — the line names where the value comes from
  if ! conf_dir >/dev/null 2>&1; then
    warn "$(conf_label dir): invalid dir value — using ai (expected a relative path like ai, .ai or docs/sdd)"
    info "SDD directory: ai/ (default)"
  else info "SDD directory: $SD/ ($(conf_label dir))"; fi
  if ! lang=$(conf_language 2>/dev/null); then
    warn "$(conf_label language): invalid language value — using en (expected a code like pl or pt-BR)"
    info "Artifact language: en (default)"
  else info "Artifact language: $lang ($(conf_label language))"; fi
}

cmd_status() {
  version_line
  [ -f $SD/docs/.draft ] && warn "$SD/docs/ holds unaccepted init drafts — run /regent:init to review or discard"
  found=0
  for d in $SD/changes/*/; do
    [ -d "$d" ] || continue
    n=$(basename "$d")
    [ "$n" = archive ] && continue
    found=1
    st=$(meta_field "${d}proposal.md" Status)
    counts="-"
    if [ -f "${d}tasks.md" ]; then
      counts=$(awk "$TASK_AWK" "${d}tasks.md" | awk -F'\t' '$4 == "DONE" { d++ } $4 == "TODO" || $4 == "BADBOX" { t++ } END { printf "%d/%d", d, d + t }')
    fi
    ver="none"
    if [ -f "${d}verification.md" ]; then
      ver="$(meta_field "${d}verification.md" Verdict)@$(meta_field "${d}verification.md" "Commit HEAD")"
    fi
    info "$n: Status=${st:-none} tasks=$counts verification=$ver"
  done
  [ $found -eq 1 ] || info "no active changes"
  finish
}

# --- index ----------------------------------------------------------------------------------
cmd_index() {
  specs=$(main_specs)
  [ -n "$specs" ] || { info "no files in $SD/specs/"; exit 0; }
  parse_list M "$specs" | awk "$RULES_LIB"'
    $4 == "REQ" { k = dom($2) SUBSEP $6; if (!(k in title)) { ord[++n] = k; title[k] = $7; d[k] = dom($2); id[k] = $6 }; next }
    $4 == "AC"  { nac[dom($2) SUBSEP $6]++ }
    END { for (i = 1; i <= n; i++) { k = ord[i]; printf "%s: %s %s (AC: %d)\n", d[k], id[k], title[k], nac[k] } }'
  exit 0
}

# --- tasks ----------------------------------------------------------------------------------
# The parser the other modes use, for scripts (autopilot's [DB] rule): no RESULT line; exit 0, or 1 without tasks.md.
cmd_tasks() {
  need_change "$1"
  [ -f "$SD/changes/$1/tasks.md" ] || { err "$SD/changes/$1/tasks.md: missing"; finish; }
  awk "$TASK_AWK" "$SD/changes/$1/tasks.md" | awk -F '\t' -v OFS='\t' '{ print $4, $6, $5, $7 }'
  exit 0
}

# --- stale ----------------------------------------------------------------------------------
# Reads candidates (hash, date, subject) from stdin. A commit whose files have exactly the state of
# some recorded cycle commit is a squash/rebase of that work (not a change outside the cycle).
stale_report() {
  ch=$1
  rec=$2
  c=0
  while IFS="$(printf '\t')" read -r h d subj; do
    [ -n "$h" ] || continue
    files=$(git diff-tree --no-commit-id --name-only -r "$h" 2>/dev/null)
    same=0
    set -f
    for r in $rec; do
      # shellcheck disable=SC2086
      if [ -n "$files" ] && git diff --quiet "$r" "$h" -- $files 2>/dev/null; then same=1; break; fi
    done
    set +f
    [ $same -eq 1 ] && continue
    c=$((c + 1))
    [ $c -le 5 ] && echo "WARN  $ch: $(printf '%s' "$h" | cut -c1-8) $d $subj — change files touched outside the SDD cycle"
  done
  [ $c -gt 5 ] && echo "WARN  $ch: … and $((c - 5)) more commits outside the cycle"
  return 0
}

# A commit that touches an archived change's files and is not part of the SDD cycle changed code
# outside the cycle — the main spec may no longer describe the truth (hotfix without a follow-up, manual fix).
# A commit belongs to the cycle when: it is recorded in some tasks.md as "commit: <hash>"
# (/regent:apply 4c), its subject contains a change's ticket key (Ticket field — survives
# squash and rebase), it touches ai/changes/ (a project that does version ai/), or its files
# have the state of a recorded cycle commit (squash without the key in the subject).
cmd_stale() {
  keys=$(for f in $SD/changes/*/proposal.md $SD/changes/archive/*/proposal.md; do
    [ -f "$f" ] && meta_field "$f" Ticket
  done | grep -vE '^(NONE|none|-)?$|[][/ ]' | sort -u)
  in_repo=$(git log --no-merges --format=%H -- $SD/changes 2>/dev/null)
  recorded=$(grep -rhoE 'commit: [0-9a-f]{7,40}' $SD/changes 2>/dev/null | sed 's/commit: //' | cut -c1-7 | sort -u)
  rec_full=$(for h in $recorded; do git rev-parse -q --verify "$h^{commit}" 2>/dev/null; done)
  found=0
  for d in $SD/changes/archive/*/; do
    [ -d "$d" ] || continue
    n=$(basename "$d")
    day=$(printf '%s' "$n" | cut -c1-10)
    case "$day" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) continue ;; esac
    paths=$(affected_paths "${d}design.md")
    [ -n "$paths" ] || continue
    found=1
    set -f
    # shellcheck disable=SC2086
    log=$(git log --no-merges --since="$day 23:59:59" --format='%H%x09%ad%x09%s' --date=short -- $paths 2>/dev/null)
    rc=$?
    set +f
    [ $rc -eq 0 ] || { warn "$n: git log failed — skipped"; continue; }
    cands=$(printf '%s\n' "$log" | INREPO="$in_repo" RECORDED="$recorded" KEYS="$keys" awk -F'\t' '
      BEGIN {
        m = split(ENVIRON["INREPO"], r, "\n");   for (i = 1; i <= m; i++) full[r[i]] = 1
        m = split(ENVIRON["RECORDED"], r, "\n"); for (i = 1; i <= m; i++) short[r[i]] = 1
        nk = split(ENVIRON["KEYS"], key, "\n")
      }
      # ticket key as a whole word: PROJ-7 does not match PROJ-70 or XPROJ-7
      function ticketed(subj,   i, k, s, p, abs, base, a, b) {
        for (i = 1; i <= nk; i++) {
          k = key[i]; if (k == "") continue
          s = subj; base = 0
          while ((p = index(s, k)) > 0) {
            abs = base + p
            a = (abs == 1) ? "" : substr(subj, abs - 1, 1); b = substr(subj, abs + length(k), 1)
            if (a !~ /[A-Za-z0-9]/ && b !~ /[A-Za-z0-9]/) return 1
            s = substr(s, p + 1); base = abs
          }
        }
        return 0
      }
      $1 != "" && !($1 in full) && !(substr($1, 1, 7) in short) && !ticketed($3) { print }')
    # each line names the archive directory (2026-11-12-name), not the bare name: two archived changes of one name
    # stay apart
    emit "$(printf '%s\n' "$cands" | stale_report "$n" "$rec_full")"
  done
  [ $found -eq 1 ] || info "no archived changes with Affected Files"
  finish
}

# --- dispatch ---------------------------------------------------------------------------------
[ $# -ge 1 ] || usage
mode=$1
shift
case "$mode" in
  -h|--help|help) usage ;;
  change|preflight|postmerge|drift|diff|recheck) [ $# -ge 1 ] || usage ;;
  renumber) [ $# -ge 2 ] || usage ;;
  tasks) [ $# -ge 1 ] || usage ;;
  next-req|status|index|stale|drift-key|overlap) ;;
  *) usage ;;
esac
[ -d "$SD" ] || { echo "ERROR no $SD/ directory — run in the SDD project root"; exit 2; }

case "$mode" in
  change)    cmd_change "$1" ;;
  preflight) cmd_preflight "$1" ;;
  postmerge) cmd_postmerge "$1" ;;
  drift)     cmd_drift "$1" ;;
  drift-key) cmd_drift_key "${1:-}" ;;
  overlap)   cmd_overlap ;;
  diff)      cmd_diff "$1" "${2:-}" ;;
  recheck)   cmd_recheck "$1" ;;
  next-req)  cmd_next_req ;;
  renumber)  cmd_renumber "$1" "$2" "${3:-}" ;;
  status)    cmd_status ;;
  index)     cmd_index ;;
  tasks)     cmd_tasks "$1" ;;
  stale)     cmd_stale ;;
esac
