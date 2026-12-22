#!/usr/bin/env bash
# dashboard.sh — HTML kanban board of the SDD cycle: every change in ai/changes/ by stage.
#
# Writes data.js (one summary per change — active and archived alike, from one awk parser — plus the requirements
# index and Claude Code usage per run from scripts/usage.sh) next to a copy of templates/dashboard.html and of its
# script files (PAGE_FILES). The files of a change and the dates of its task commits go to active/<dir>.js or
# archive/<dir>.js, each main spec to specs/<domain>.js, which the page loads only when that change or domain is
# opened; data.js carries the signature of every active/<dir>.js and specs/<domain>.js, so an open one reloads
# when it changed. The page works from file:// with no server and re-reads data.js every 2 s, so with --watch it
# follows the work live. The archive part is rebuilt only when ai/changes/archive/ changed. Collectors: per active
# change `sdd-check.sh change` (health) and `drift`, for all of them `overlap` and `index`, and on full builds only
# `preflight` of the changes in Propose / Approved, `stale` for the archive and the changes of other local branches
# and worktrees (branches()); all cached in checks/, so a build runs them again
# only when their answer can have changed. Read-only for the project: it writes only to the output directory and,
# next to it, the home page across projects (index_update): <root>/index.js, a line per board, and <root>/index.html.
#
# Usage (in the project root):  bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh [--out DIR] [--watch [SEC]] [--open] [--force]
#                                bash ${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh --export FILE
#   --out DIR      output directory (default: ${REGENT_BOARDS:-~/.cache/regent/boards}/<project>-<checksum>,
#                  the same path for every session of the project, so a browser tab stays valid); the
#                  directory above it gets the home page of every board there (index.html), unless it lies
#                  inside the project
#   --watch [SEC]  rebuild data.js every SEC seconds (default 3) until Ctrl-C
#   --open         open the board in the default browser
#   --force        build although another Regent root with a newer version wrote this board last (<board>/.writer):
#                  without it a hook build exits silently and a build by hand prints an INFO line and writes nothing
#   --export FILE  write a snapshot instead: one self-contained HTML file (the page, its data and the files of every
#                  change and main spec inlined, no polling) to attach to an MR or send; built in a temporary
#                  directory (the board's caches only read), nothing written to the board or the project
#   --hook EVENT   quiet build for the plugin hooks (scripts/hooks/dashboard-refresh.sh): start | turn | tool;
#                  one build at a time per board (a request during a build makes it run once more),
#                  "tool" at most every 20 s, "start" also checks every archived file
# Environment: REGENT_BOARD_IDLE — days without activity (a commit, a file edit, a run) after which a card warns
#   "idle" (default 7, 0 = never);
#   REGENT_BOARD_BRANCHES=0 — no cards for the changes of other local branches and worktrees;
#   REGENT_BOARD_OVERLAP=0 — no overlap of the active changes (no sdd-check.sh overlap);
#   REGENT_BOARD_EDITOR — the editor the file tabs open in: vscode (default), cursor, idea, phpstorm, webstorm, none;
#   REGENT_BOARD_TICKET_URL — the address of a ticket, {id} for its key (https://jira.example.com/browse/{id});
#   REGENT_BOARD_COMMIT_URL — the address of a task commit, {sha} for its hash (default: from the origin remote,
#   GitHub or GitLab style), none = no commit links.
#   Each REGENT_BOARD_* also is a plugin option (board_idle, board_branches, board_overlap, board_editor,
#   board_ticket_url, board_commit_url — scripts/lib/regent-options.sh); the variable, when set, wins.
# Output: "Board: <path to index.html>" ("Snapshot: <file>" with --export). Exit code: 0 = board written, 2 = wrong
#   usage, no ai/ or the snapshot could not be written.

set -u
# the board carries the full text of ai/changes/* (active/, archive/): readable by the user only (shared Linux hosts)
umask 077
# numbers in data.js with a decimal point whatever the user's locale (awk printf %.2f under pl_PL gives "0,50")
LC_NUMERIC=C
export LC_NUMERIC
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/regent-options.sh"
. "$HERE/lib/regent-version.sh"
TEMPLATE="$HERE/../templates/dashboard.html"
# the page loads its logic (dashboard-lib.js) and the views kept apart from index.html with <script src>: each is
# copied next to index.html on every build, the logic first
PAGE_FILES="dashboard-lib.js dashboard-insights.js dashboard-specs.js"
# the home page across projects, copied to the directory above the board with dashboard-lib.js (index_update)
INDEX_PAGE="$HERE/../templates/dashboard-index.html"
CHECK="$HERE/sdd-check.sh"
# the SDD directory (dir in .claude/regent.conf, default ai): every path of the project below starts with it; exported for
# the awk programs (ENVIRON["SD"]) and passed to the page in data.js (its file links)
. "$HERE/lib/regent-conf.sh"
SD=$(conf_dir 2>/dev/null)
export SD
ARCH=$SD/changes/archive
TOOL_INTERVAL=20
# the idle threshold of the cards, passed to the page in data.js; anything but a whole number gives the default
IDLE=$(opt_value REGENT_BOARD_IDLE board_idle); IDLE=${IDLE:-7}
case "$IDLE" in ''|*[!0-9]*) IDLE=7 ;; esac
# the modification time of a file, "<epoch> <path>": BSD stat on macOS and the BSDs (by its path: GNU coreutils may
# come first in PATH), GNU stat elsewhere (Linux, Git Bash)
case "${OSTYPE:-}" in
  darwin*|freebsd*|openbsd*|netbsd*) STAT=(/usr/bin/stat -f '%m %N') ;;
  *) STAT=(stat -c '%Y %n') ;;
esac
# 0: no ghost cards of the changes on other local branches and worktrees (branches())
BRANCHES=$(opt_value REGENT_BOARD_BRANCHES board_branches); BRANCHES=${BRANCHES:-1}
# 0: no overlap of the active changes (overlap()): no sdd-check.sh overlap, the cache removed
OVERLAP=$(opt_value REGENT_BOARD_OVERLAP board_overlap); OVERLAP=${OVERLAP:-1}
# The links of the page, passed in data.js: the editor of the file tabs (with the absolute project root) and the
# address of a ticket ({id} = its key). Anything outside the list, or a ticket URL that is not http(s) with {id},
# gives the default.
EDITOR_LINK=$(opt_value REGENT_BOARD_EDITOR board_editor); EDITOR_LINK=${EDITOR_LINK:-vscode}
case "$EDITOR_LINK" in vscode|cursor|idea|phpstorm|webstorm|none) ;; *) EDITOR_LINK=vscode ;; esac
TICKET_URL=$(opt_value REGENT_BOARD_TICKET_URL board_ticket_url)
case "$TICKET_URL" in http://*'{id}'*|https://*'{id}'*) ;; *) TICKET_URL="" ;; esac
# The address of a task commit ({sha} = its hash): "none" turns the links off; an http(s) pattern with {sha}, no
# credentials (no "@" before the path) and no space or quote is used as it is; anything else, or nothing, derives it
# from the origin remote (commit_url()).
COMMIT_OPT=$(opt_value REGENT_BOARD_COMMIT_URL board_commit_url)
case "$COMMIT_OPT" in
  none) ;;
  http://*'{sha}'*|https://*'{sha}'*)
    a=${COMMIT_OPT#*://}; a=${a%%/*}
    case "$a" in *@*|'') COMMIT_OPT="" ;; esac
    case "$COMMIT_OPT" in *[[:space:]\"\'\<\>\\]*) COMMIT_OPT="" ;; esac ;;
  *) COMMIT_OPT="" ;;
esac

usage() { sed -n '2,/^# Output:/p' "$0" | sed -E 's/^# ?//'; exit 2; }

out=""
noindex=0
export=""
watch=0
open=0
hook=""
force=0
while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
    --watch)
      watch=3; shift
      case "${1:-}" in
        ''|--*) ;;
        *[!0-9]*|0) usage ;;
        *) watch=$1; shift ;;
      esac ;;
    --open) open=1; shift ;;
    --force) force=1; shift ;;
    --export) [ $# -ge 2 ] && [ -n "$2" ] || usage; export=$2; shift 2 ;;
    --hook)
      [ $# -ge 2 ] || usage
      case "$2" in start|turn|tool) hook=$2 ;; *) usage ;; esac
      shift 2 ;;
    *) usage ;;
  esac
done

# hooks build only in an SDD project (ai/docs/, as session-context.sh) — not for any repo with an ai/ dir
[ -n "$hook" ] && [ ! -d "$SD/docs" ] && exit 0
if [ ! -d "$SD" ]; then
  echo "ERROR no $SD/ directory — run in the SDD project root (/regent:init first)"; exit 2
fi
[ -f "$TEMPLATE" ] || { echo "ERROR missing $TEMPLATE"; exit 2; }
for f in $PAGE_FILES dashboard-index.html; do [ -f "$HERE/../templates/$f" ] || { echo "ERROR missing $HERE/../templates/$f"; exit 2; }; done

# a snapshot is a one-off build: not with the hooks or --watch
[ -n "$export" ] && { [ -n "$hook" ] || [ "$watch" -gt 0 ] || [ $open -eq 1 ]; } && usage

project=$(basename "$(pwd)")
if [ -z "$out" ]; then
  sum=$(pwd | cksum | cut -d' ' -f1)
  boards=$(opt_value REGENT_BOARDS boards_dir)
  out="${boards:-${HOME:-/tmp}/.cache/regent/boards}/$project-$sum"
  # a board built before the umask: close its directory too
  [ -n "$export" ] || { [ -d "$out" ] && chmod go-rwx "$out" 2>/dev/null; }
fi
if [ -n "$export" ]; then
  # the snapshot builds in a temporary directory, warmed with a copy of the board's collector and usage caches
  # (read, never written): the board and the project stay as they are; no home page
  warm=$out; noindex=1
  out=$(mktemp -d "${TMPDIR:-/tmp}/regent-export.XXXXXX") || { echo "ERROR cannot create a temporary directory"; exit 2; }
  trap 'rm -rf "$out"' EXIT
  for d in checks usage-cache; do [ -d "$warm/$d" ] && cp -Rp "$warm/$d" "$out/" 2>/dev/null; done
fi
mkdir -p "$out" 2>/dev/null || { echo "ERROR cannot create $out"; exit 2; }

# --- who wrote the board last (docs/dashboard.md#two-versions-one-board) ------------------------------------
# Two plugin roots (a checkout and a cache directory, an old session still running after an update) can write one
# board. <board>/.writer holds `<version><TAB><root>` of the last build; a build whose own version is lower than the
# version of the root recorded there, which still exists, leaves the board alone: a hook exits silently, a build by
# hand prints an INFO line (--force builds anyway). The same root, a root that is gone or has no plugin.json, no
# record, or a version that cannot be compared, never blocks. data.js carries "writer" (this version): a data.js
# without it, over a board this version wrote before, means an older plugin wrote it since — "older" (the time) shows
# the page's banner for 24 hours.
MY_ROOT=$(cd "$HERE/.." && pwd)
MY_VER=$(regent_version "$MY_ROOT" 2>/dev/null)
OLDER_TTL=86400
# newer_writer <writer file>: 0 when the root recorded there is another one with a newer version than this script's
newer_writer() {
  local rv="" rr="" cur
  [ "$force" = 1 ] && return 1
  [ -n "$MY_VER" ] && [ -f "$1" ] || return 1
  # a .writer that no build has touched for an hour: that version is no longer in use — it does not block
  [ -z "$(find "$1" -mmin +60 2>/dev/null)" ] || return 1
  IFS=$'\t' read -r rv rr < "$1" 2>/dev/null
  [ -n "$rr" ] && [ "$rr" != "$MY_ROOT" ] && [ -d "$rr" ] || return 1
  cur=$(regent_version "$rr") || return 1
  ver_lt "$MY_VER" "$cur"
}
# writer_note <writer file>: the INFO line of a refused build by hand
writer_note() {
  local rv="" rr=""
  IFS=$'\t' read -r rv rr < "$1" 2>/dev/null
  echo "INFO the board was written by Regent ${rv:-?} ($rr), newer than this one ($MY_VER) — left as it is; --force builds it anyway"
}
# writer_stamp <writer file>: this version and root, a temporary file and mv
writer_stamp() {
  [ -n "$MY_VER" ] || return 0
  [ "$(cat "$1" 2>/dev/null)" = "$(printf '%s\t%s' "$MY_VER" "$MY_ROOT")" ] && { touch "$1" 2>/dev/null; return 0; }
  printf '%s\t%s\n' "$MY_VER" "$MY_ROOT" > "$1.tmp.$$" && mv -f "$1.tmp.$$" "$1"
}

git=0
git rev-parse --is-inside-work-tree >/dev/null 2>&1 && git=1
# the absolute project root for the editor links of the page (a Windows path under Git Bash); none in a snapshot,
# which leaves this machine
root=$PWD
[ -n "$export" ] && root=""
[ -n "$root" ] && command -v cygpath >/dev/null 2>&1 && root=$(cygpath -m "$root")

# Records for the awk writers, one per line, tab-separated (few processes: Git Bash on Windows pays per fork):
#   P project branch | I index-file | X usage-file | U dir last-commit-date | K sha date subject | O overlap-file
#   S domain path (a main spec: written to specs/<domain>.js) | G branches-file (changes of other branches)
#   T stale-file (archived changes touched outside the cycle) | L commit-url (the address of a task commit, {sha})
#   C name dir drift errors warnings health-file preflight-errors preflight-warnings preflight-file touched (active
#     change; touched: the modification time of its newest file, epoch seconds)
#   A name dir archived-date (archived change)
#   F relative-path path | W change reason (an ABANDONED row of a History table in ai/specs/)
# An F record belongs to the C or A before it; P, I, X, U, K, O, S, G, T and L come before the first C, W before
# the first A.

# K records for the "commit: <hash>" traces in the given tasks.md files.
commits() {
  [ $git -eq 1 ] || return 0
  shas=$(cat "$@" 2>/dev/null | grep -oE 'commit: [0-9a-f]{7,40}' | sed 's/commit: //' | sort -u \
    | git cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null | awk '$2 == "commit" { print $1 }')
  # shellcheck disable=SC2086
  [ -n "$shas" ] && git log --no-walk=unsorted --format='K%x09%H%x09%cs%x09%s' $shas 2>/dev/null
  return 0
}

files() {
  for f in "$1"/*.md "$1"/*/*.md; do
    [ -f "$f" ] && printf 'F\t%s\t%s\n' "${f#"$1"/}" "$f"
  done
}

# --- collectors of sdd-check.sh, cached per change in $out/checks/ -----------------------------------------
# A collector runs again only when its key changed; the first line of a cache file is the key it was built for.
#   <dir>.health  key | errors warnings | the ERROR / WARN lines of `sdd-check.sh change <dir>`
#   <dir>.preflight  key | errors warnings | the ERROR / WARN lines of `sdd-check.sh preflight <dir>` (full builds)
#   <dir>.drift   repo key | scoped key | the number of files changed since verification (`sdd-check.sh drift`)
#                 | the "gone" paths of the scoped key
#   overlap       key | "change<TAB>other<TAB>what they share" per pair of active changes (`sdd-check.sh overlap`)
#   index         key | the requirements index of ai/specs/ (`sdd-check.sh index`)
#   branches      key | "branch<TAB>dir<TAB>status<TAB>done<TAB>total<TAB>worktree" per change of another branch
#   stale         key | the WARN lines of `sdd-check.sh stale` (archived changes touched outside the cycle)
#   commits       key | the address of a task commit derived from the origin remote ({sha}; commit_url())
# Every key holds the checksum of sdd-check.sh (a plugin update runs everything again) and the signature of
# the change: checksum, size and name of each of its files, and whether git tracks it.
checks_start() {
  cc="$out/checks"; tab=$(printf '\t'); nl='
'
  mkdir -p "$cc"
  ckeep="$nl"; repo=""; rtop=""; dwrote=""
  # shellcheck disable=SC2046
  set -- $(cksum < "$CHECK"); cver="${1:-0}.${2:-0}"
  # health also reads the main specs (REQ numbers the tasks refer to) and the mode of ai/ (TRACKED: an
  # untracked artifact of an approved change is an ERROR)
  mode=""
  [ $git -eq 1 ] && { git check-ignore -q --no-index "$SD/" 2>/dev/null; mode=$?; }
  # shellcheck disable=SC2046
  set -- $(cksum "$SD"/specs/*.md 2>/dev/null | cksum); ssum="${1:-0}.${2:-0}"; hver="$cver.$ssum.$mode"
  csigs=$(
    {
      [ $git -eq 1 ] && git -c core.quotePath=false ls-files -- "$SD/changes" ":(exclude)$ARCH" 2>/dev/null
      echo
      for d in "$SD"/changes/*/; do
        d=${d%/}
        [ "$d" != "$ARCH" ] || continue
        for f in "$d"/*.md "$d"/*/*.md; do [ -f "$f" ] && printf '%s\0' "$f"; done
      done > "$out/.cfiles"
      xargs -0 cksum < "$out/.cfiles" 2>/dev/null
      # the modification time of the same files: the last activity of a change (the idle days of its card)
      printf '\t\n'
      xargs -0 "${STAT[@]}" < "$out/.cfiles" 2>/dev/null
    } | awk '
      BEGIN { CH = ENVIRON["SD"] "/changes/"; CL = length(CH) }
      !sep { if ($0 == "") sep = 1; else tracked[$0] = 1; next }
      $0 == "\t" { st = 1; next }
      # "<epoch> <path>": the newest file per change
      st {
        i = index($0, " "); p = substr($0, i + 1); r = substr(p, CL + 1); k = index(r, "/")
        if (!i || substr(p, 1, CL) != CH || !k) next
        d = substr(r, 1, k - 1); t = substr($0, 1, i - 1) + 0
        if (t > mt[d]) mt[d] = t
        next
      }
      {
        i = index($0, " "); j = index(substr($0, i + 1), " ")
        if (!i || !j) next
        p = substr($0, i + j + 1); r = substr(p, CL + 1); k = index(r, "/")
        if (substr(p, 1, CL) != CH || !k) next
        d = substr(r, 1, k - 1)
        if (!(d in sig)) ord[++n] = d
        sig[d] = sig[d] substr(r, k + 1) ":" substr($0, 1, i - 1) ":" substr($0, i + 1, j - 1) ((p in tracked) ? ":t;" : ";")
        # what `sdd-check.sh overlap` reads: design.md and the deltas of every change
        f = substr(r, k + 1)
        if (f == "design.md" || f ~ /^specs\//) osig = osig r ":" substr($0, 1, i - 1) ":" substr($0, i + 1, j - 1) ";"
        # what `sdd-check.sh preflight` reads of the active changes: their deltas
        if (f ~ /^specs\//) psig = psig r ":" substr($0, 1, i - 1) ":" substr($0, i + 1, j - 1) ";"
      }
      # the three lines of all changes first, cut off below: a pattern over a long string costs bash per character
      END {
        printf "%s\n%s\n", osig, psig
        for (d in mt) printf "//%s/%d", d, mt[d]
        printf "//\n"
        for (i = 1; i <= n; i++) printf "%s\t%s\n", ord[i], sig[ord[i]]
      }')
  osig=${csigs%%"$nl"*}; csigs=${csigs#*"$nl"}
  psig=${csigs%%"$nl"*}; csigs=${csigs#*"$nl"}
  # "//<dir>/<epoch>" per change (a directory name holds no "/"): change_sig reads its own
  cmt=${csigs%%"$nl"*}; csigs=$nl${csigs#"$cmt"}$nl
}

# The signature of the files of change $1, from checks_start: csig.
change_sig() {
  csig=""; ctouch=0
  case "$csigs" in *"$nl$1$tab"*) csig=${csigs#*"$nl$1$tab"}; csig=${csig%%"$nl"*} ;; esac
  case "$cmt" in *"//$1/"*) ctouch=${cmt#*"//$1/"}; ctouch=${ctouch%%/*} ;; esac
  case "$ctouch" in ''|*[!0-9]*) ctouch=0 ;; esac
}

# `sdd-check.sh "$@"`: cerr, cwarn, and clines — its ERROR and WARN lines (no INFO, no RESULT).
check_lines() {
  cerr=0; cwarn=0; clines=""
  while IFS= read -r l; do
    case "$l" in
      "ERROR "*) cerr=$((cerr + 1)) ;;
      "WARN "*) cwarn=$((cwarn + 1)) ;;
      *) continue ;;
    esac
    clines="$clines$l$nl"
  done <<EOF_CHECK
$("$BASH" "$CHECK" "$@" 2>/dev/null)
EOF_CHECK
}

# Health of change $1: herr, hwarn, and the cache file hfile with the lines from its third line on.
health() {
  hfile="$cc/$1.health"; key="$hver|$csig"; herr=""; hwarn=""; k=""
  ckeep="$ckeep$1.health$nl"
  [ -f "$hfile" ] && { IFS= read -r k; read -r herr hwarn; } < "$hfile" 2>/dev/null
  if [ "$k" = "$key" ]; then
    case "$herr.$hwarn" in *[!0-9.]*|.*|*.) ;; *) return 0 ;; esac
  fi
  check_lines change "$1"; herr=$cerr; hwarn=$cwarn
  printf '%s\n%s %s\n%s' "$key" "$herr" "$hwarn" "$clines" > "$hfile.tmp" && mv -f "$hfile.tmp" "$hfile"
}

# Preflight (`sdd-check.sh preflight <dir>`: the REQ numbers of the delta against ai/specs/, the other active
# changes, the main specs of the default branch and the deltas of other branches) of the changes in Propose and
# Approved — those with a proposal and a delta, Status not Rejected, no task checked off when Approved (pcand).
# Not constant-time (it reads the default branch and greps every branch), so it runs on full builds only. Its key:
# sdd-check.sh, the main specs, the deltas of every active change and the archived changes (pkey — known on any
# build, no process) and the tips of all branches (prefs — full builds only). A hook tick or a --watch tick keeps
# a cached answer while pkey is the same, else shows none until the next full build. A full build runs the changes
# without a cached answer before the changes are read, up to 8 at a time; preflight() then reads the cache.
pf_start() {
  pcand="$nl"; prefs=""
  n=0; last=""
  for d in "$ARCH"/*/; do [ -d "$d" ] && { n=$((n + 1)); last=$d; }; done
  pkey="p1|$cver|$ssum|$psig|$n:$last"
  [ "$bmode" = full ] || return 0
  set --
  for d in "$SD"/changes/*/; do
    d=${d%/}
    [ "$d" != "$ARCH" ] && [ -f "$d/proposal.md" ] || continue
    for f in "$d"/specs/*.md; do
      [ -f "$f" ] && { set -- "$@" "$d/proposal.md"; [ ! -f "$d/tasks.md" ] || set -- "$@" "$d/tasks.md"; }
      break
    done
  done
  [ $# -gt 0 ] || return 0
  # the Status of proposal.md and the tasks checked off in tasks.md (outside a fenced block), as the card reads them
  pcand=$nl$(awk "$AWK_LIB"'
    FNR == 1 { d = FILENAME; sub(/\/[^\/]*$/, "", d); sub(/.*\//, "", d); if (!(d in st)) { ord[++n] = d; st[d] = ""; dn[d] = 0 }
      fence = 0; isp = (FILENAME ~ /\/proposal\.md$/) }
    { sub(/\r$/, "") }
    isp { if (st[d] == "") st[d] = meta($0, "Status"); next }
    /^[ \t]*(```|~~~)/ { fence = !fence; next }
    !fence && /^[ \t]*- \[[xX]\]/ { dn[d]++ }
    END { for (i = 1; i <= n; i++) { d = ord[i]; if (st[d] != "Rejected" && !(st[d] == "Approved" && dn[d])) print d } }' "$@")$nl
  prefs=nogit
  # shellcheck disable=SC2046
  [ $git -eq 1 ] && set -- $(git for-each-ref --format='%(objectname) %(refname) %(symref)' refs/heads refs/remotes 2>/dev/null | cksum) \
    && prefs="${1:-0}.${2:-0}"
  # the changes whose answer is not cached, up to 8 at a time (a fetch moves the branch tips: every one runs again)
  pn=0
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    k=""; [ -f "$cc/$d.preflight" ] && IFS= read -r k < "$cc/$d.preflight" 2>/dev/null
    [ "$k" != "$pkey|$prefs" ] || continue
    pf_run "$d" &
    pn=$((pn + 1))
    [ $((pn % 8)) -ne 0 ] || wait
  done <<EOF_PCAND
$pcand
EOF_PCAND
  [ $pn -eq 0 ] || wait
  return 0
}

# Runs preflight of change $1 and writes its cache file: perr, pwarn.
pf_run() {
  check_lines preflight "$1"; perr=$cerr; pwarn=$cwarn
  printf '%s|%s\n%s %s\n%s' "$pkey" "$prefs" "$perr" "$pwarn" "$clines" > "$cc/$1.preflight.tmp" \
    && mv -f "$cc/$1.preflight.tmp" "$cc/$1.preflight"
}

# Preflight of change $1: perr, pwarn, and the cache file pfile ("" when none) with the lines from its third line on.
preflight() {
  pfile="$cc/$1.preflight"; perr=0; pwarn=0; k=""; pe=""; pw=""
  [ -f "$pfile" ] && { IFS= read -r k; read -r pe pw; } < "$pfile" 2>/dev/null
  case "$pe.$pw" in *[!0-9.]*|.*|*.) k="" ;; esac
  if [ "$bmode" != full ]; then
    case "$k" in "$pkey|"*) ckeep="$ckeep$1.preflight$nl"; perr=$pe; pwarn=$pw; return 0 ;; esac
    pfile=""; return 0
  fi
  case "$pcand" in *"$nl$1$nl"*) ;; *) pfile=""; return 0 ;; esac
  ckeep="$ckeep$1.preflight$nl"
  [ "$k" = "$pkey|$prefs" ] && { perr=$pe; pwarn=$pw; return 0; }
  pf_run "$1"
}

# The requirements index (`sdd-check.sh index`, a map of ai/specs/): ifile, the index from its second line on. It runs
# again when a main spec changed.
spec_index() {
  ifile="$cc/index"; key="$cver|$ssum"; k=""
  ckeep="${ckeep}index$nl"
  [ -f "$ifile" ] && IFS= read -r k < "$ifile" 2>/dev/null
  [ "$k" = "$key" ] && return 0
  { printf '%s\n' "$key"; "$BASH" "$CHECK" index 2>/dev/null; } > "$ifile.tmp" && mv -f "$ifile.tmp" "$ifile"
}

# The changes of other local branches and worktrees (ghost cards on the board; no remote branch, no fetch):
# bfile, a line "branch<TAB>dir<TAB>status<TAB>done<TAB>total<TAB>worktree" per active change from its second
# line on. A branch is read from its tip without a checkout — one `git grep` over all of them for the lines of
# proposal.md and tasks.md that hold the status, a task or a fence; a branch checked out in another worktree from
# that worktree's files on disk (also what is not committed there). The branch of this working tree is skipped:
# its changes are the board. Not constant-time, so a full build only (start hook, a run by hand); a hook tick
# (turn, tool) and a --watch tick keep the last answer — or have none until the next full build. It runs again
# when its key changed: the tips of the branches, the worktrees and the signature of their change files.
branches() {
  bfile="$cc/branches"
  { [ $git -eq 1 ] && [ "$BRANCHES" != 0 ]; } || return 0
  ckeep="${ckeep}branches$nl"
  [ "$bmode" = full ] || return 0
  me=$(git rev-parse --show-toplevel 2>/dev/null); cur=$(git symbolic-ref -q HEAD 2>/dev/null)
  # the other worktrees: "path<TAB>branch" (branch empty when detached)
  wls=""; wbr="$nl"; wp=""
  while IFS= read -r l; do
    case "$l" in
      "worktree "*) wp=${l#worktree } ;;
      "branch "*) [ "$wp" = "$me" ] || { wls="$wls$wp$tab${l#branch }$nl"; wbr="$wbr${l#branch }$nl"; }; wp="" ;;
      "detached") [ "$wp" = "$me" ] || wls="$wls$wp$tab$nl"; wp="" ;;
    esac
  done <<EOF_WT
$(git worktree list --porcelain 2>/dev/null)
EOF_WT
  # the other local branches and their tips (the key)
  refs=""; tips=""
  while read -r t r; do
    [ -n "$r" ] && [ "$r" != "$cur" ] || continue
    case "$wbr" in *"$nl$r$nl"*) continue ;; esac
    refs="$refs $r"; tips="$tips $t"
  done <<EOF_REFS
$(git for-each-ref --format='%(objectname) %(refname)' refs/heads 2>/dev/null)
EOF_REFS
  wfiles=""
  while IFS="$tab" read -r wp wb; do
    [ -n "$wp" ] || continue
    for f in "$wp/$SD"/changes/*/proposal.md "$wp/$SD"/changes/*/tasks.md; do [ -f "$f" ] && wfiles="$wfiles$f$nl"; done
  done <<EOF_WLS
$wls
EOF_WLS
  # shellcheck disable=SC2046
  set -- $({ printf '%s\n%s\n%s\n' "$refs" "$tips" "$wls"; [ -z "$wfiles" ] || printf '%s' "$wfiles" | tr '\n' '\0' | xargs -0 cksum 2>/dev/null; } | cksum)
  key="b1|${1:-0}.${2:-0}"; k=""
  [ -f "$bfile" ] && IFS= read -r k < "$bfile" 2>/dev/null
  [ "$k" = "$key" ] && return 0
  {
    printf '%s\n' "$key"
    {
      while IFS="$tab" read -r wp wb; do
        [ -n "$wp" ] || continue
        printf '%s' "$wfiles" | while IFS= read -r f; do
          case "$f" in "$wp/$SD"/changes/*) printf 'F\t%s\t%s\t%s\n' "$wb" "$wp" "$f" ;; esac
        done
      done <<EOF_WLS
$wls
EOF_WLS
      # shellcheck disable=SC2086
      [ -z "$refs" ] || git grep -I --full-name -E -e '^#' -e 'Status' -e '^[[:space:]]*- \[.?\]' -e '^[[:space:]]*(```|~~~)' \
        $refs -- "$SD/changes/*/proposal.md" "$SD/changes/*/tasks.md" 2>/dev/null
    } | awk -F'\t' "$AWK_LIB$GHOST_AWK"
  } > "$bfile.tmp" && mv -f "$bfile.tmp" "$bfile"
}

# The archived changes whose "Affected Files" a commit changed later outside the SDD cycle (`sdd-check.sh stale`,
# one run for the whole archive): sfile, its WARN lines from its second line on. A git log per archived change and
# a diff per candidate commit — not constant-time, so a full build only (start hook, a run by hand); a hook tick and
# a --watch tick keep the last answer, or have none until the next full build. It runs again when its key changed:
# sdd-check.sh, HEAD (the commits it reads) and every file under ai/changes/ (the recorded commits, the ticket keys,
# "Affected Files" of the archive).
stale() {
  sfile="$cc/stale"
  { [ $git -eq 1 ] && [ -d "$ARCH" ]; } || return 0
  ckeep="${ckeep}stale$nl"
  [ "$bmode" = full ] || return 0
  # shellcheck disable=SC2046
  set -- $({ git rev-parse -q --verify HEAD 2>/dev/null; find "$SD/changes" -type f -print0 2>/dev/null | xargs -0 cksum 2>/dev/null; } | cksum)
  key="s1|$cver|${1:-0}.${2:-0}"; k=""
  [ -f "$sfile" ] && IFS= read -r k < "$sfile" 2>/dev/null
  [ "$k" = "$key" ] && return 0
  check_lines stale
  printf '%s\n%s' "$key" "$clines" > "$sfile.tmp" && mv -f "$sfile.tmp" "$sfile"
}

# The web address of the origin remote: $1 = its URL (ssh "git@host:group/repo.git", "ssh://…", "git://…",
# "http(s)://…"); prints the address of a commit with {sha} for its hash — "https://github.com/<owner>/<repo>/commit/{sha}"
# on github.com, "https://<host>/<group>/<repo>/-/commit/{sha}" (GitLab style) on any other host — or nothing (a local
# path, a file:// remote, a character outside the safe set). Credentials ("user:token@") and an ssh port are dropped;
# an http(s) port stays. No process.
remote_web() {
  local u=$1 sch=https port="" h="" p=""
  case "$u" in
    http://*|https://*) sch=${u%%://*}; u=${u#*://}; h=${u%%/*}; p=${u#"$h"}; h=${h##*@}; port=${h#"${h%%:*}"}; h=${h%%:*} ;;
    ssh://*|git://*|git+ssh://*) u=${u#*://}; h=${u%%/*}; p=${u#"$h"}; h=${h##*@}; h=${h%%:*} ;;
    *://*) return 0 ;;
    *:*) h=${u%%:*}; p=/${u#*:}; case "$h" in */*) return 0 ;; esac; h=${h##*@} ;;
    *) return 0 ;;
  esac
  p=${p#/}; p=${p%/}; p=${p%.git}; p=${p%/}
  # a one-letter "host" is a Windows drive (C:/repos/x), not a remote
  case "$h" in ''|?|*[!A-Za-z0-9.-]*) return 0 ;; esac
  case "$port" in ''|:[0-9]*) ;; *) return 0 ;; esac
  case "$port" in :*[!0-9]*) return 0 ;; esac
  case "$p" in ''|*[!A-Za-z0-9._~/-]*|*//*|*..*) return 0 ;; esac
  case "$p" in */*) ;; *) return 0 ;; esac
  case "$h" in
    github.com|www.github.com) printf '%s://github.com/%s/commit/{sha}\n' "$sch" "$p" ;;
    *) printf '%s://%s%s/%s/-/commit/{sha}\n' "$sch" "$h" "$port" "$p" ;;
  esac
}

# The address of a task commit for the page (curl, "" for none): REGENT_BOARD_COMMIT_URL / board_commit_url when it
# is a valid pattern ("none": no links), else derived from the origin remote (remote_web). The remote is read on
# full builds only (one git config call) and cached in checks/commits, its key the checksum of the remote URL — a
# hook tick and a --watch tick reuse the answer. Neither the cache nor data.js holds credentials: remote_web drops
# them.
commit_url() {
  ufile="$cc/commits"; curl=""
  [ "$COMMIT_OPT" = none ] && return 0
  [ -n "$COMMIT_OPT" ] && { curl=$COMMIT_OPT; return 0; }
  [ $git -eq 1 ] || return 0
  ckeep="${ckeep}commits$nl"
  k=""; v=""
  [ -f "$ufile" ] && { IFS= read -r k; IFS= read -r v; } < "$ufile" 2>/dev/null
  if [ "$bmode" = full ]; then
    ru=$(git config --get remote.origin.url 2>/dev/null)
    # shellcheck disable=SC2046
    set -- $(printf '%s' "$ru" | cksum); key="u1|${1:-0}.${2:-0}"
    if [ "$k" != "$key" ]; then
      v=$(remote_web "$ru")
      printf '%s\n%s\n' "$key" "$v" > "$ufile.tmp" && mv -f "$ufile.tmp" "$ufile"
    fi
  else
    case "$k" in 'u1|'*) ;; *) v="" ;; esac
  fi
  case "$v" in http://*'{sha}'*|https://*'{sha}'*) curl=$v ;; esac
}

# Overlap of the active changes (`sdd-check.sh overlap`, one run for all of them): ofile, with a line
# "change<TAB>other change<TAB>what they share" per pair from its second line on. It runs again when design.md
# or a delta of any change changed — the files it reads. REGENT_BOARD_OVERLAP=0: none (ofile ""), the cache removed.
overlap() {
  ofile="$cc/overlap"; key="$cver|$osig"; k=""
  [ "$OVERLAP" != 0 ] || { ofile=""; return 0; }
  ckeep="${ckeep}overlap$nl"
  [ -f "$ofile" ] && IFS= read -r k < "$ofile" 2>/dev/null
  [ "$k" = "$key" ] && return 0
  lines=""
  while IFS= read -r l; do
    case "$l" in "WARN  $SD/changes/"*": overlaps "*" — "*) ;; *) continue ;; esac
    l=${l#"WARN  $SD/changes/"}; rest=${l#*": overlaps "}
    lines="$lines${l%%": overlaps "*}$tab${rest%%" — "*}$tab${rest#*" — "}$nl"
  done <<EOF_OVERLAP
$("$BASH" "$CHECK" overlap 2>/dev/null)
EOF_OVERLAP
  printf '%s\n%s' "$key" "$lines" > "$ofile.tmp" && mv -f "$ofile.tmp" "$ofile"
}

# The state of the whole repo as `sdd-check.sh drift` sees it (repo) and its root (rtop) — once per build,
# when a change needs it.
repo_key() {
  rk=$("$BASH" "$CHECK" drift-key 2>/dev/null)
  rtop=${rk%%"$nl"*}; rtop=${rtop#top }
  # shellcheck disable=SC2046
  set -- $(printf '%s\n' "$rk" | cksum); repo="${1:-0}.${2:-0}"
}

# Whether a path of $1 (one per line, relative to the repo root) exists on disk.
on_disk() {
  while IFS= read -r g; do
    [ -n "$g" ] && [ -e "$rtop/$g" ] && return 0
  done <<EOF_GONE
$1
EOF_GONE
  return 1
}

# Drift of change $1 (directory $2): the number of its files that changed since verification. The answer of
# `sdd-check.sh drift` depends on the files of the change, HEAD and the working tree, and takes a while for
# a change verified long ago, so it is asked again only when one of them changed:
#   1. the files of the change and the repo key (HEAD, every modified tracked file) are those of the cached
#      answer, and no file deleted since verification lies on disk (untracked: drift reads it, the repo key
#      does not) → the answer, with no process started;
#   2. else the scoped key (`sdd-check.sh drift-key <dir>`: the verified commit, the paths of the change, what
#      moved under them) is that of the cached answer → the answer; a commit or an edit elsewhere ends here;
#   3. else drift runs. Its answer is kept only when the scoped key is the same after the run as before it —
#      the hooks build while an agent edits and commits.
# Step 1, and a change with nothing to compare: returns 1 when `drift` is settled, 0 when the scoped key decides.
drift_cached() {
  dname=$1; dfile="$cc/$1.drift"; drift=0; k1=""; k2=""; n=""; gone=""
  if [ $git -ne 1 ] || [ ! -f "$2/verification.md" ]; then
    [ -f "$dfile" ] && rm -f "$dfile"
    return 1
  fi
  [ -n "$repo" ] || repo_key
  key="$cver|$repo|$csig"
  [ -f "$dfile" ] && {
    IFS= read -r k1; IFS= read -r k2; read -r n
    while IFS= read -r g; do gone="$gone$g$nl"; done
  } < "$dfile" 2>/dev/null
  case "$n" in ''|*[!0-9]*) k1=""; k2=""; n="" ;; esac
  if [ -n "$k1" ] && [ "$k1" = "$key" ] && ! on_disk "$gone"; then
    ckeep="$ckeep$dname.drift$nl"; drift=$n
    return 1
  fi
  if ! grep -qE '^Verdict:[[:space:]]*\**PASS' "$2/verification.md"; then
    [ -f "$dfile" ] && rm -f "$dfile"
    return 1
  fi
  return 0
}

# The scoped keys of step 2 for every change that needs one, before the changes are read: one sdd-check.sh per
# change, up to 8 at a time — after a commit or an edit of a source file every verified change asks for its
# key, and each answer is a handful of git processes. <dir>.key in checks/; drift_of reads it and removes it.
drift_keys() {
  kpre="$nl"; kn=0
  [ $git -eq 1 ] || return 0
  for d in "$SD"/changes/*/; do
    d=${d%/}
    [ -d "$d" ] && [ "$d" != "$ARCH" ] || continue
    dir=${d##*/}
    change_sig "$dir"
    drift_cached "$dir" "$d" || continue
    "$BASH" "$CHECK" drift-key "$dir" > "$cc/$dir.key" 2>/dev/null &
    kpre="$kpre$dir$nl"; kn=$((kn + 1))
    [ $((kn % 8)) -ne 0 ] || wait
  done
  [ $kn -eq 0 ] || wait
}

drift_of() {
  drift_cached "$1" "$2" || return 0
  case "$kpre" in
    *"$nl$dname$nl"*) kout=$(cat "$cc/$dname.key" 2>/dev/null); rm -f "$cc/$dname.key" ;;
    *) kout=$("$BASH" "$CHECK" drift-key "$dname" 2>/dev/null) ;;
  esac
  # shellcheck disable=SC2046
  set -- $(printf '%s\n' "$kout" | cksum); new="$cver|${1:-0}.${2:-0}"
  case "$kout" in "commit "*) ;; *) new="" ;; esac
  if [ -n "$new" ] && [ "$new" = "$k2" ]; then
    drift=$n
  else
    drift=$("$BASH" "$CHECK" drift "$dname" 2>/dev/null | grep -c '^WARN .* changed since verification')
    drift=${drift:-0}
    # the tree moved during the run: the answer belongs to no key
    [ -n "$new" ] && [ "$kout" != "$("$BASH" "$CHECK" drift-key "$dname" 2>/dev/null)" ] && new=""
  fi
  if [ -z "$new" ]; then
    [ -f "$dfile" ] && rm -f "$dfile"
    return 0
  fi
  gone=""
  case "$nl$kout" in *"${nl}gone "*)
    while IFS= read -r g; do
      case "$g" in "gone "*) gone="$gone${g#gone }$nl" ;; esac
    done <<EOF_KEY
$kout
EOF_KEY
  esac
  if on_disk "$gone"; then key="-"; else dwrote="$dwrote$dfile$nl"; fi
  ckeep="$ckeep$dname.drift$nl"
  printf '%s\n%s\n%s\n%s' "$key" "$new" "$drift" "$gone" > "$dfile.tmp" && mv -f "$dfile.tmp" "$dfile"
}

# After the last change: the cache files of changes that are gone are removed; and when the repo moved during
# the build, the answers written in it lose their repo key (step 1 of drift_of) — the scoped key still stands.
checks_end() {
  for f in "$cc"/*; do
    [ -f "$f" ] || continue
    case "$ckeep" in *"$nl${f##*/}$nl"*) ;; *) rm -f "$f" ;; esac
  done
  [ -n "$dwrote" ] || return 0
  was=$repo; repo_key
  [ "$repo" != "$was" ] || return 0
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    gone=""
    { IFS= read -r k1; IFS= read -r k2; read -r n; while IFS= read -r g; do gone="$gone$g$nl"; done; } < "$f"
    printf '%s\n%s\n%s\n%s' "-" "$k2" "$n" "$gone" > "$f.tmp" && mv -f "$f.tmp" "$f"
  done <<EOF_WROTE
$dwrote
EOF_WROTE
}

manifest_active() {
  branch=""
  [ $git -eq 1 ] && branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
  printf 'P\t%s\t%s\n' "$project" "$branch"
  checks_start
  spec_index
  printf 'I\t%s\n' "$ifile"
  for f in "$SD"/specs/*.md; do
    [ -f "$f" ] || continue
    s=${f##*/}; printf 'S\t%s\t%s\n' "${s%.md}" "$f"
  done
  "$BASH" "$HERE/usage.sh" --tsv --cache "$out/usage-cache" > "$out/.usage" 2>/dev/null
  printf 'X\t%s\n' "$out/.usage"
  if [ $git -eq 1 ]; then
    # newest first, so the first date seen per change directory is its last commit
    git -c core.quotePath=false log --format='>%cs' --name-only --relative -- "$SD/changes" 2>/dev/null | awk '
      BEGIN { CH = ENVIRON["SD"] "/changes/" }
      /^>/ { d = substr($0, 2); next }
      index($0, CH) == 1 {
        c = substr($0, length(CH) + 1); if (!index(c, "/")) next; sub(/\/.*/, "", c)
        if (c != "archive" && !(c in seen)) { seen[c] = 1; printf "U\t%s\t%s\n", c, d }
      }'
  fi
  commits "$SD"/changes/*/tasks.md
  overlap
  [ -z "$ofile" ] || printf 'O\t%s\n' "$ofile"
  branches
  [ -f "$bfile" ] && case "$ckeep" in *"${nl}branches$nl"*) printf 'G\t%s\n' "$bfile" ;; esac
  stale
  [ -f "$sfile" ] && case "$ckeep" in *"${nl}stale$nl"*) printf 'T\t%s\n' "$sfile" ;; esac
  commit_url
  printf 'L\t%s\n' "$curl"
  drift_keys
  pf_start
  for d in "$SD"/changes/*/; do
    d=${d%/}
    [ -d "$d" ] && [ "$d" != "$ARCH" ] || continue
    dir=${d##*/}
    change_sig "$dir"
    health "$dir"
    drift_of "$dir" "$d"
    preflight "$dir"
    printf 'C\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$dir" "$dir" "$drift" "$herr" "$hwarn" "$hfile" "$perr" "$pwarn" "$pfile" "$ctouch"
    files "$d"
  done
  checks_end
}

manifest_archive() {
  commits "$ARCH"/*/tasks.md
  # why a change was abandoned: /regent:archive --abandon writes it to the History table of the main spec,
  # "| date | change | type | ABANDONED: reason |" — not to the files of the change
  for f in "$SD"/specs/*.md; do [ -f "$f" ] && printf '%s\0' "$f"; done | xargs -0 grep -h 'ABANDONED' 2>/dev/null | awk -F'|' '
    NF >= 6 { r = $5; sub(/^[ \t]+/, "", r); sub(/[ \t]+$/, "", r); if (r !~ /^ABANDONED/) next
      c = $3; gsub(/[ \t`*]/, "", c); sub(/^ABANDONED:?[ \t]*/, "", r); if (c != "") printf "W\t%s\t%s\n", c, r }'
  for d in "$ARCH"/*/; do
    d=${d%/}
    [ -d "$d" ] || continue
    dir=${d##*/}
    name=$dir
    archived=""
    case "$dir" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-?*) archived=${dir:0:10}; name=${dir:11} ;; esac
    printf 'A\t%s\t%s\t%s\n' "$name" "$dir" "$archived"
    files "$d"
  done
}

# Escaping by concatenation, not gsub: backslashes in a gsub replacement differ between awks (macOS awk, mawk, gawk).
AWK_LIB='
function esc(s,   o) {
  gsub(/\r/, "", s); o = ""
  while (match(s, /[\\"]/)) { o = o substr(s, 1, RSTART - 1) "\\" substr(s, RSTART, 1); s = substr(s, RSTART + 1) }
  return o s
}
function q(s) { return "\"" esc(s) "\"" }
# Field value like sdd-check.sh meta_field: "| Field | value |" or "Field: value"; first word unless it has a "/".
function meta(l, k,   v, a) {
  gsub(/[*`]/, "", l)
  if (l ~ ("^\\|[ \t]*" k "[ \t]*\\|")) { v = l; sub("^\\|[ \t]*" k "[ \t]*\\|", "", v); sub(/\|.*$/, "", v) }
  else if (l ~ ("^" k ":[ \t]")) { v = l; sub("^" k ":", "", v) }
  else return ""
  sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
  if (v !~ /\//) { split(v, a, /[ \t]+/); v = a[1] }
  return v
}
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
# The file p as one JSON string; skip: its first lines to leave out (the key of a cache file).
function file(p, skip,   l, o, n, i) {
  o = ""; n = 0; i = 0
  while ((getline l < p) > 0) if (++i > skip) o = o (n++ ? "\\n" : "") esc(l)
  close(p)
  return "\"" o "\""
}
'

# The one parser of a change, active (C) or archived (A): a summary record on stdout — every field the board
# and the archive table show, read like sdd-check.sh meta_field and its tasks parser — and the files and task
# commits of the change in $OUT/.active.new/<dir>.js or $OUT/archive/<dir>.js. With a P record (the active
# part) the summaries are wrapped in the head of data.js: project, branch, index, usage, "changes":[…].
# A new summary field: read it in scan() from a file scan() already walks, reset it in the C/A rule, print it
# in flush() — `base` when the archive table needs it too, else the active record only — and read it in
# cardModel() of templates/dashboard-lib.js (docs/dashboard.md lists the fields). A value that is not in the
# files of the change comes from a cached collector: drift, health and preflight in the C record, overlap — one
# answer for all changes — in the file of the O record.
CHANGE_AWK='
# The line without <!-- comments -->, like stripComments() of the page. A comment may span lines: the text
# before it joins the text after it, and cskip = 1 while the line ends inside the comment (nothing to read yet).
function uncomment(l,   o, i) {
  o = chold; chold = ""
  for (;;) {
    if (incom) {
      i = index(l, "-->")
      if (!i) { chold = o; cskip = 1; return "" }
      l = substr(l, i + 3); incom = 0
    }
    i = index(l, "<!--")
    if (!i) break
    o = o substr(l, 1, i - 1); l = substr(l, i + 4); incom = 1
  }
  cskip = 0
  return o l
}
# The ERROR / WARN lines of a health or preflight cache file (checks/<dir>.health, .preflight: from its third line).
function checks(p,   l, o, n, i) {
  o = ""; n = 0; i = 0
  if (p != "") { while ((getline l < p) > 0) if (++i > 2) o = o (n++ ? "\\n" : "") esc(l); close(p) }
  return "\"" o "\""
}
# checks/overlap ("change<TAB>other<TAB>item, item, …" from its second line on) → ov[change]: per other change
# its name and how many items they share (the summary: the card names the change); ovl[change]: the same with the
# first 6 items (active/<dir>.js: the panel lists what is shared).
function overlaps(p,   l, a, it, n, i, o, first) {
  first = 1
  while ((getline l < p) > 0) {
    if (first) { first = 0; continue }
    if (split(l, a, "\t") < 3) continue
    n = split(a[3], it, ", "); o = ""
    for (i = 1; i <= n && i <= 6; i++) o = o (i > 1 ? "," : "") q(it[i])
    ov[a[1]] = ov[a[1]] (ov[a[1]] == "" ? "" : ",") "[" q(a[2]) "," n "]"
    ovl[a[1]] = ovl[a[1]] (ovl[a[1]] == "" ? "" : ",") "[" q(a[2]) ",[" o "]," n "]"
  }
  close(p)
}
# The kind of a stage status, as stageKind() of the page: the first marker decides — bad (❌ 🔴 FAIL BLOCK), warn
# (⚠ 🟡 WARN), ok (✅ PASS OK) or na (N/A); a word counts only as a whole word, in any case.
function wordat(s, w,   i, p, b, a) {
  p = 0
  while ((i = index(substr(s, p + 1), w)) > 0) {
    p += i
    b = (p > 1) ? substr(s, p - 1, 1) : ""; a = substr(s, p + length(w), 1)
    if (b !~ /[A-Z0-9_]/ && a !~ /[A-Z0-9_]/) return p
  }
  return 0
}
function skind(s,   u, best, at, i, i2, k, m, w) {
  u = toupper(s); best = ""; at = 0
  split("bad ❌|bad 🔴|bad =FAIL|bad =BLOCK|warn ⚠|warn 🟡|warn =WARN|ok ✅|ok =PASS|ok =OK|na =N/A", m, "|")
  for (k = 1; k in m; k++) {
    i = index(m[k], " "); w = substr(m[k], i + 1)
    i2 = (substr(w, 1, 1) == "=") ? wordat(u, substr(w, 2)) : index(u, w)
    if (i2 && (!at || i2 < at)) { at = i2; best = substr(m[k], 1, i - 1) }
  }
  return best
}
# A requirement a change touched (the "reqs" field): r its number, k a letter of what it did — a (ADDED),
# m (MODIFIED), r (REMOVED) in a delta, t (named by a task of tasks.md).
function addreq(r, k, dom) {
  if (!(r in rq)) rqo[++nrq] = r
  if (!index(rq[r], k)) rq[r] = rq[r] k
  # the domains of the deltas that name it (specs/<domain>.md): "at:auth" — the Specs tab lists the ADDED ones that
  # no main spec holds yet as pending
  if (dom != "" && !index("," rqd[r] ",", "," dom ",")) rqd[r] = rqd[r] (rqd[r] == "" ? "" : ",") dom
}
function scan(p, rel,   l, u, o, n, fence, insum, s, h, tg, isdone, c, sn, urun, nc, i, cmd, dsec) {
  o = ""; n = 0; fence = 0; insum = 0; incom = 0; chold = ""; cskip = 0; urun = 0; dsec = ""
  while ((getline l < p) > 0) {
    o = o (n++ ? "\\n" : "") esc(l)
    sub(/\r$/, "", l)
    if (rel == "proposal.md") {
      if (st == "") st = meta(l, "Status")
      if (ty == "") ty = meta(l, "Type")
      if (ty == "") ty = meta(l, "Typ")
      if (tk == "") tk = meta(l, "Ticket")
      if (cr == "") cr = meta(l, "Created")
      if (cr == "") cr = meta(l, "Data utworzenia")
      # legacy "Date" / "Data" (older proposals): the first such row, when it holds a date — the header of the
      # decisions table ("| Date | Type | …") does not — as dated() of the page
      if (crd == "") { crd = meta(l, "Date"); if (crd != "" && crd !~ DAY) crd = "-" }
      if (crp == "") { crp = meta(l, "Data"); if (crp != "" && crp !~ DAY) crp = "-" }
      if (og == "") og = meta(l, "Origin")
      u = uncomment(l)
      if (cskip) continue
      # the first line of text under "### Summary"; a proposal without one: under "### What is the problem?"
      if (u ~ /^### Summary/) { insum = 1; continue }
      if (u ~ /^### What is the problem\?/) { insum = 2; continue }
      if (insum && u ~ /^#/) insum = 0
      else if (insum && u ~ /[^ \t]/ && u !~ /^[ \t]*(\[|\|)/) {
        if (insum == 1 && sm == "") sm = trim(u)
        if (insum == 2 && sm2 == "") sm2 = trim(u)
        insum = 0
      }
    } else if (rel == "tasks.md") {
      if (l ~ /^[ \t]*(```|~~~)/) { fence = !fence; continue }
      if (fence) continue
      if (l ~ /^[ \t]*- \[.?\]/) {
        tot++; isdone = (l ~ /^[ \t]*- \[[xX]\]/); if (isdone) dn++
        # tasks per layer; a task without a [BE] / [FE] / [DB] tag counts as BE
        tg = match(l, /\[(BE|FE|DB)\]/) ? substr(l, RSTART + 1, 2) : "BE"
        if (!(tg in lt)) { lord[++nl] = tg; lt[tg] = 0; ld[tg] = 0 }
        lt[tg]++; if (isdone) ld[tg]++
        # the first unchecked task: /regent:apply --tasks <n>
        if (!isdone && !hastodo) { hastodo = 1; todo = match(l, /T-[0-9]+/) ? substr(l, RSTART, RLENGTH) : "" }
        s = l
        while (match(s, /REQ-[0-9]+/)) { addreq(substr(s, RSTART, RLENGTH), "t"); s = substr(s, RSTART + RLENGTH) }
      }
      if (size == "" && match(l, /Size:[ \t]*[SML]/)) size = substr(l, RSTART + RLENGTH - 1, 1)
      s = l
      while (match(s, /commit: [0-9a-f]+/)) {
        h = substr(s, RSTART + 8, 7); s = substr(s, RSTART + RLENGTH)
        if ((h in kc) && !(h in seenc)) { seenc[h] = 1; cm = cm (cm == "" ? "" : "\\n") kc[h] }
      }
    } else if (rel == "verification.md") {
      if (vd == "") vd = meta(l, "Verdict")
      if (vdt == "") vdt = meta(l, "Date")
      # legacy "Data:" of the verification header
      if (vdl == "") vdl = meta(l, "Data")
      # One run per stage table ("| # | Stage | Status |"), as parseRuns() of the page: a heading or a line
      # that is no table row ends the table; the latest run that checked a stage gives its state.
      u = uncomment(l)
      if (cskip) continue
      s = tolower(u)
      if (u ~ /^(#|##|###|####)[ \t]+/) vcur = 0
      else if (s ~ /^\**verdict\**:\**./ || s ~ /^\**(date|data)\**:\**./) continue
      else if (u ~ /^\|[ \t]*#[ \t]*\|/) { vcur = 1; vnew = 1 }
      else if (vcur && u ~ /^\|[ \t]*[0-9]+[ \t]*\|[^|]*\|[^|]*\|/) {
        if (vnew) { vruns++; vnew = 0 }
        split(u, c, "|"); sn = c[2] + 0
        if (!(sn in srun)) sord[++ns] = sn
        sname[sn] = trim(c[3]); sstat[sn] = trim(c[4]); srun[sn] = vruns
        if (skind(c[4]) == "bad") vf = vf (vf == "" ? "" : ",") sprintf("[%d,%d,%s]", vruns, sn, q(sname[sn]))
      }
      else if (vcur && u !~ /^\|/) vcur = 0
    } else if (rel ~ /^specs\/[^\/]+\.md$/) {
      # a delta: the REQ headings under ADDED, MODIFIED and REMOVED (as sdd-check.sh reads them)
      if (l ~ /^[ \t]*(```|~~~)/) { fence = !fence; continue }
      if (fence) continue
      u = uncomment(l)
      if (cskip) continue
      if (u ~ /^## /) { s = toupper(trim(substr(u, 4))); dsec = (s ~ /^ADDED/) ? "a" : (s ~ /^MODIFIED/) ? "m" : (s ~ /^REMOVED/) ? "r" : ""; continue }
      if (dsec != "" && match(u, /^### REQ-[0-9]+/)) addreq(substr(u, 5, RLENGTH - 4), dsec, substr(rel, 7, length(rel) - 9))
    } else if (rel == "usage.md") {
      if (ucost == "") ucost = meta(l, "Cost USD")
      if (uact == "") uact = meta(l, "Active seconds")
      if (ureg == "") ureg = meta(l, "Regent")
      # the "## Runs" table: per command its runs and cost (the cell with /regent:, the last cell)
      if (l ~ /^#/) { urun = (l ~ /^## Runs/); continue }
      if (urun && l ~ /^\|/ && l ~ /\/regent:/) {
        nc = split(l, c, "|"); cmd = ""
        for (i = 2; i < nc; i++) if (c[i] ~ /\/regent:/) { cmd = c[i]; gsub(/[ \t`]/, "", cmd); sub(/^\/regent:/, "", cmd); break }
        if (cmd == "") continue
        s = c[nc - 1]; gsub(/[ \t$]/, "", s)
        if (!(cmd in ucr)) uco[++ucn] = cmd
        ucr[cmd]++; ucc[cmd] += s + 0
      }
    }
  }
  close(p)
  if (rel == "proposal.md") hasp = (o != "")
  if (rel == "verification.md") hasv = (o != "")
  return "\"" o "\""
}
function head() {
  if (!inhead || started++) return
  printf "\"project\":%s,\"branch\":%s,\"root\":%s,\"editor\":%s,\"tickets\":%s,\"commiturl\":%s,\"idle\":%d,\"sdd\":%s,\"index\":%s,\"usage\":%s,\"stale\":{%s},\"ghosts\":[%s],\"changes\":[", \
    q(proj), q(br), q(ENVIRON["ROOT"]), q(ENVIRON["EDITOR_LINK"]), q(ENVIRON["TICKET_URL"]), q(curl), ENVIRON["IDLE"] + 0, q(ENVIRON["SD"]), (idx == "" ? "\"\"" : idx), (usg == "" ? "\"\"" : usg), stl, gh
}
# checks/branches ("branch<TAB>dir<TAB>status<TAB>done<TAB>total<TAB>worktree" from its second line on) → gh, the
# "ghosts" of data.js: [branch, dir, status, done, total, worktree] per change of another branch.
function ghosts(p,   l, a, i) {
  i = 0
  while ((getline l < p) > 0) {
    if (++i < 2 || split(l, a, "\t") < 6) continue
    # a snapshot (--export) names a worktree by its directory, not by its absolute path
    if (ENVIRON["EXPORT"] != "") sub(/.*\//, "", a[6])
    gh = gh (gh == "" ? "" : ",") sprintf("[%s,%s,%s,%d,%d,%s]", q(a[1]), q(a[2]), q(a[3]), a[4], a[5], q(a[6]))
  }
  close(p)
}
# checks/stale (the WARN lines of `sdd-check.sh stale` from its second line on, "WARN  <archive dir>: <text>"; a
# cache written before sdd-check.sh named the directory: "WARN  <name>: …") → stl, the "stale" of data.js: per
# archive directory (or name) its lines, without the "— change files touched …" tail; staleInfo() of the page maps
# a directory exactly and falls back to the name.
function stales(p,   l, i, j, nm, r, k, zl, zo, nz) {
  i = 0; nz = 0
  while ((getline l < p) > 0) {
    if (++i < 2 || substr(l, 1, 6) != "WARN  ") continue
    l = substr(l, 7); j = index(l, ": "); if (!j) continue
    nm = substr(l, 1, j - 1); r = substr(l, j + 2)
    sub(/ — change files touched outside the SDD cycle$/, "", r)
    if (!(nm in zl)) zo[++nz] = nm
    zl[nm] = (zl[nm] == "" ? "" : zl[nm] ",") q(r)
  }
  close(p)
  for (k = 1; k <= nz; k++) stl = stl (k > 1 ? "," : "") q(zo[k]) ":[" zl[zo[k]] "]"
}
function flush(   p, base, i, j, t, ly, sg, cc, rs) {
  if (dir == "") return
  head()
  if (sm == "") sm = sm2
  if (cr == "") cr = (crd ~ DAY) ? crd : (crp ~ DAY) ? crp : ""
  if (vdt == "") vdt = vdl
  rs = ""
  for (i = 1; i <= nrq; i++) rs = rs (i > 1 ? "," : "") q(rqo[i]) ":" q(rq[rqo[i]] (rqd[rqo[i]] == "" ? "" : ":" rqd[rqo[i]]))
  base = sprintf("\"type\":%s,\"status\":%s,\"ticket\":%s,\"created\":%s,\"size\":\"%s\",\"done\":%d,\"total\":%d,\"verdict\":%s,\"vdate\":%s,\"summary\":%s", \
    q(ty), q(st), q(tk), q(cr), size, dn, tot, q(vd), q(vdt), q(sm))
  if (kind == "A") {
    cc = ""
    for (i = 1; i <= ucn; i++) cc = cc (i > 1 ? "," : "") sprintf("[%s,%d,%.2f]", q(uco[i]), ucr[uco[i]], ucc[uco[i]])
    printf "%s{\"name\":%s,\"dir\":%s,\"archived\":\"%s\",%s,\"cost\":%s,\"active\":%s,\"regent\":%s,\"vruns\":%d,\"vfail\":[%s],\"cmdcost\":[%s],\"why\":%s,\"reqs\":{%s}}", \
      (nrec++ ? "," : ""), q(name), q(dir), arch, base, q(ucost), q(uact), q(ureg), vruns, vf, cc, q((name in why) ? why[name] : ""), rs
    p = ENVIRON["OUT"] "/archive/" dir ".js"
  } else {
    ly = ""
    for (i = 1; i <= nl; i++) ly = ly (i > 1 ? "," : "") sprintf("[\"%s\",%d,%d]", lord[i], ld[lord[i]], lt[lord[i]])
    for (i = 2; i <= ns; i++) for (j = i; j > 1 && sord[j - 1] > sord[j]; j--) { t = sord[j]; sord[j] = sord[j - 1]; sord[j - 1] = t }
    sg = ""
    for (i = 1; i <= ns; i++) sg = sg (i > 1 ? "," : "") sprintf("[%d,%s,%s,%d]", sord[i], q(sname[sord[i]]), q(sstat[sord[i]]), srun[sord[i]])
    printf "%s{\"name\":%s,\"dir\":%s,\"place\":\"active\",\"archived\":\"\",\"updated\":\"%s\",\"touched\":%d,\"drift\":%d,\"health\":[%d,%d],\"preflight\":[%d,%d],\"overlap\":[%s],%s,\"origin\":%s,\"proposal\":%d,\"verification\":%d,\"todo\":%s,\"layers\":[%s],\"vruns\":%d,\"stages\":[%s],\"vfail\":[%s],\"reqs\":{%s}}", \
      (nrec++ ? "," : ""), q(name), q(dir), upd[dir], tch, drift, herr, hwarn, perr, pwarn, ov[dir], base, q(og), hasp, hasv, q(todo), ly, vruns, sg, vf, rs
    p = ENVIRON["OUT"] "/.active.new/" dir ".js"
  }
  printf "window.%s(%s,{\"commits\":\"%s\",\"files\":[%s]%s});\n", (kind == "A" ? "regentArchive" : "regentActive"), q(dir), cm, fl, \
    (kind == "A" ? "" : ",\"health\":" checks(hfile) ",\"preflight\":" checks(pfile) ",\"overlap\":[" ovl[dir] "]") > p
  close(p)
  dir = ""
}
BEGIN { DAY = "^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]" }
$1 == "P" { inhead = 1; proj = $2; br = $3; next }
$1 == "I" { idx = file($2, 1); next }
$1 == "S" { p = ENVIRON["OUT"] "/.specs.new/" $2 ".js"; printf "window.regentSpec(%s,%s);\n", q($2), file($3) > p; close(p); next }
$1 == "X" { usg = file($2); next }
$1 == "U" { upd[$2] = $3; next }
$1 == "O" { overlaps($2); next }
$1 == "G" { ghosts($2); next }
$1 == "T" { stales($2); next }
$1 == "L" { curl = $2; next }
$1 == "W" { why[$2] = $3; next }
$1 == "K" { kc[substr($2, 1, 7)] = esc($2) "\t" esc($3) "\t" esc($4); next }
$1 == "C" || $1 == "A" {
  flush()
  kind = $1; name = $2; dir = $3; arch = ($1 == "A" ? $4 : ""); drift = ($1 == "C" ? $4 + 0 : 0)
  herr = ($1 == "C" ? $5 + 0 : 0); hwarn = ($1 == "C" ? $6 + 0 : 0); hfile = ($1 == "C" ? $7 : "")
  perr = ($1 == "C" ? $8 + 0 : 0); pwarn = ($1 == "C" ? $9 + 0 : 0); pfile = ($1 == "C" ? $10 : ""); tch = ($1 == "C" ? $11 + 0 : 0)
  ty = st = tk = cr = crd = crp = og = size = vd = vdt = vdl = sm = sm2 = cm = fl = ucost = uact = ureg = todo = vf = ""
  dn = tot = nf = hasp = hasv = hastodo = nl = vruns = vcur = vnew = ns = ucn = 0
  split("", seenc); split("", lt); split("", ld); split("", srun); split("", ucr); split("", ucc); split("", rq); split("", rqd); nrq = 0
  next
}
$1 == "F" { fl = fl (nf++ ? "," : "") "[" q($2) "," scan($3, $2) "]"; next }
END { flush(); head(); if (inhead) printf "]" }
'

# The changes of other branches (branches()): from F records ("F<TAB>branch<TAB>worktree<TAB>file", a file read
# whole) and the lines of `git grep` ("refs/heads/<branch>:ai/changes/<dir>/<file>:<line>"), one line per change
# with a proposal.md: branch, dir, its Status, the done and all tasks of its tasks.md (a task inside a fenced
# block does not count, as on the card), the worktree path ("" for a branch read from git).
GHOST_AWK='
function take(b, w, path, l,   p, k, n) {
  # the SDD directory (one or more segments) becomes one placeholder segment: p[3] the change, p[4] its file
  if (index(path, ENVIRON["SD"] "/changes/") != 1) return
  n = split("_/" substr(path, length(ENVIRON["SD"]) + 2), p, "/")
  if (n != 4 || p[3] == "archive") return
  sub(/\r$/, "", l); k = b SUBSEP p[3]
  if (!(k in br)) { ord[++nk] = k; br[k] = b; dr[k] = p[3]; wt[k] = w; st[k] = ""; dn[k] = 0; tot[k] = 0; fn[k] = 0 }
  if (p[4] == "proposal.md") { hasp[k] = 1; if (st[k] == "") st[k] = meta(l, "Status"); return }
  if (p[4] != "tasks.md") return
  if (l ~ /^[ \t]*(```|~~~)/) { fn[k] = !fn[k]; return }
  if (fn[k] || l !~ /^[ \t]*- \[.?\]/) return
  tot[k]++; if (l ~ /^[ \t]*- \[[xX]\]/) dn[k]++
}
$1 == "F" && NF >= 4 {
  b = $2; sub(/^refs\/heads\//, "", b); w = $3; f = $4; rel = substr(f, length(w) + 2)
  while ((getline l < f) > 0) take((b == "" ? "(detached)" : b), w, rel, l)
  close(f); next
}
{
  i = index($0, ":" ENVIRON["SD"] "/changes/"); if (!i) next
  b = substr($0, 1, i - 1); r = substr($0, i + 1); j = index(r, ":"); if (!j) next
  sub(/^refs\/heads\//, "", b); take(b, "", substr(r, 1, j - 1), substr(r, j + 1))
}
END { for (i = 1; i <= nk; i++) { k = ord[i]; if (hasp[k]) printf "%s\t%s\t%s\t%d\t%d\t%s\n", br[k], dr[k], st[k], dn[k], tot[k], wt[k] } }
'

# Whether the archive changed since the last build. The first build of a run checks every file (`find`);
# a --watch tick checks only the mtime of the archive directory, which changes when /regent:archive moves
# a change in (a stat per file costs seconds on Windows with a long history). An edit inside an already
# archived change shows on the next run. The main specs are checked too, file by file (a handful): the reason
# of an abandoned change lands in a History table there after the move.
archive_fresh() {
  [ -d "$ARCH" ] && [ -f "$out/.archive" ] && [ -f "$out/.astamp" ] && [ ! "$0" -nt "$out/.astamp" ] || return 1
  for f in "$SD"/specs/*.md; do [ -f "$f" ] && [ "$f" -nt "$out/.astamp" ] && return 1; done
  if [ "$1" = full ]; then
    [ -z "$(find "$ARCH" -newer "$out/.astamp" 2>/dev/null | head -n 1)" ]
    return
  fi
  [ ! "$ARCH" -nt "$out/.astamp" ]
}

archive_part() {
  archive_fresh "$1" && return 0
  touch "$out/.astamp.new"
  rm -rf "$out/archive"
  mkdir -p "$out/archive"
  manifest_archive | OUT="$out" awk -F'\t' "$AWK_LIB$CHANGE_AWK" > "$out/.archive.new"
  mv -f "$out/.archive.new" "$out/.archive"
  mv -f "$out/.astamp.new" "$out/.astamp"
}

# The files the parser wrote to .$1.new/ → $1/ (active: one per active change, specs: one per main spec): one
# cksum for all of them, a file is replaced only when its checksum or size differs from the last build's ($2),
# and the file of a change or a spec that is gone is removed. Prints "$3":{"<name>":"<checksum>"} for data.js —
# the page reloads an open change or domain on a new one.
sync_files() {
  new="$out/.$1.new"; act="$out/$1"; nl='
'
  old="$nl$(cat "$out/$2" 2>/dev/null)$nl"
  sums=$(cd "$new" 2>/dev/null && cksum -- *.js 2>/dev/null)
  keep="$nl"; sigs=""
  while read -r sum size f; do
    [ -n "$f" ] || continue
    keep="$keep$f$nl"
    if [ ! -f "$act/$f" ]; then mv -f "$new/$f" "$act/$f"
    else case "$old" in *"$nl$sum $size $f$nl"*) ;; *) mv -f "$new/$f" "$act/$f" ;; esac
    fi
    d=${f%.js}; d=${d//\\/\\\\}; d=${d//\"/\\\"}
    sigs="$sigs${sigs:+,}\"$d\":\"$sum\""
  done <<EOF_SUMS
$sums
EOF_SUMS
  for f in "$act"/*.js; do
    [ -f "$f" ] || continue
    case "$keep" in *"$nl${f##*/}$nl"*) ;; *) rm -f "$f" ;; esac
  done
  printf '%s\n' "$sums" > "$out/$2"
  printf ',"%s":{%s}' "$3" "$sigs"
}

# The home page across projects: the directory above the board ($iroot — ~/.cache/regent/boards/, or the parent of
# --out) holds index.html (a copy of templates/dashboard-index.html), dashboard-lib.js and index.js, one line per
# board there: window.regentIndex({"dir":…,"project":…,"path":…,"generated":…,"sig":…}). The page reads each
# board's data.js and counts with the board's own logic. Several boards build at the same time (one build per board,
# any number of boards): index.js is rewritten under a lock ($iroot/.index.lock, gone after a minute if a build was
# killed) to a temporary file and moved in. A line whose board directory is gone is dropped. No index when the
# parent of the board lies inside the project (--out .board): the script never writes to the project.
# $1: changed (data.js was written) — else only a full build or a board with no line yet updates the index.
# A quick build reads the root from .indexed (no process for it); a full build also refreshes the page copies.
index_maybe() {
  [ "$noindex" = 1 ] && return 0
  iroot=""; bdir=""
  [ -f "$out/.indexed" ] && { IFS= read -r iroot; IFS= read -r bdir; } < "$out/.indexed"
  [ "$1" = changed ] || [ "$bmode" = full ] || [ -z "$bdir" ] || return 0
  if [ "$bmode" = full ] || [ -z "$bdir" ]; then
    bdir=$(cd "$out" 2>/dev/null && pwd -P) || return 0
    iroot=${bdir%/*}; bdir=${bdir##*/}
    case "$iroot/" in "$(pwd -P)/"*|/) rm -f "$out/.indexed"; return 0 ;; esac
    printf '%s\n%s\n' "$iroot" "$bdir" > "$out/.indexed"
  fi
  index_update
}

index_update() {
  ilock="$iroot/.index.lock"
  [ -d "$ilock" ] && [ -n "$(find "$ilock" -maxdepth 0 -mmin +1 2>/dev/null)" ] && rmdir "$ilock" 2>/dev/null
  n=0
  until mkdir "$ilock" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 50 ] || return 0
    sleep 0.1
  done
  if [ "$bmode" = full ] || [ ! -f "$iroot/index.html" ] || [ ! -f "$iroot/dashboard-lib.js" ]; then
    # the home page of a newer plugin stays (its own .writer, as the board's); a missing page is copied anyway
    if [ -f "$iroot/index.html" ] && [ -f "$iroot/dashboard-lib.js" ] && newer_writer "$iroot/.writer"; then :
    else
      cmp -s "$HERE/../templates/dashboard-lib.js" "$iroot/dashboard-lib.js" || cp "$HERE/../templates/dashboard-lib.js" "$iroot/dashboard-lib.js"
      cmp -s "$INDEX_PAGE" "$iroot/index.html" || cp "$INDEX_PAGE" "$iroot/index.html"
      writer_stamp "$iroot/.writer"
    fi
  fi
  # generated and sig from the head of data.js (one line; its first bytes)
  hd=""; [ -f "$out/data.js" ] && IFS= read -r -n 300 hd < "$out/data.js"
  gen=${hd#*'"generated":"'}; gen=${gen%%'"'*}; isig=${hd#*'"sig":"'}; isig=${isig%%'"'*}
  case "$hd" in *'"sig":"'*) ;; *) gen=""; isig="" ;; esac
  jd=${bdir//\\/\\\\}; jd=${jd//\"/\\\"}
  jp=${project//\\/\\\\}; jp=${jp//\"/\\\"}
  jr=$PWD; jr=${jr//\\/\\\\}; jr=${jr//\"/\\\"}
  {
    if [ -f "$iroot/index.js" ]; then
      while IFS= read -r l; do
        case "$l" in 'window.regentIndex({"dir":"'*) ;; *) continue ;; esac
        d=${l#'window.regentIndex({"dir":"'}; d=${d%%'","project"'*}
        [ "$d" != "$jd" ] || continue
        d=${d//\\\"/\"}; d=${d//\\\\/\\}
        [ -d "$iroot/$d" ] && printf '%s\n' "$l"
      done < "$iroot/index.js"
    fi
    printf 'window.regentIndex({"dir":"%s","project":"%s","path":"%s","generated":"%s","sig":"%s"});\n' "$jd" "$jp" "$jr" "$gen" "$isig"
  } > "$iroot/.index.js.$$" && mv -f "$iroot/.index.js.$$" "$iroot/index.js"
  rmdir "$ilock" 2>/dev/null
  return 0
}

# --- the autopilot strip (docs/dashboard.md#autopilot) -----------------------------------------------------
# Only a project with <SDD directory>/autopilot.conf (SD), never in a snapshot (the state of this machine, not of the project):
# `,"autopilot":{…}` after the archive part of data.js — nothing at all without the file, so data.js stays as it
# was. Read-only and offline: autopilot's own config.sh and limits.sh are sourced in a subshell (they define
# variables and functions, run nothing) for the config, the window, the ledger sums and the snapshot (limits_check,
# _ledger_sums, _snap_read: jq; none → no snapshot); the rest are files of the autopilot home read as they are. No
# tracker call, no claude, no probe, no write. Times are epochs, so data.js changes only when the state does (the
# page measures ages and "until" against its own clock).
# Records for AUTOPILOT_AWK, one per line, tab-separated:
#   E ok error enabled autonomy mode window days outside phase wstart wend — the config (ok 0: the first ERROR line)
#   S text — the kill switch is set (the first line of STOP)       K host epoch — a tick holds the project's lock
#   B spent5h spent7d budget5h budget7d remaining reason until    W change — a worktree of autopilot on this host
#   N written five_hour.used resets five_hour_stop seven_day.used resets weekly_stop expiring — the rate-limit snapshot
#     (expiring: fit | step while the expiring weekly window is open, weekly_stop then the stop in force; else empty)
#   L time line — a ticks.log line of this project (the last 20)  Y key change step est epoch — shadow state.tsv
#   Z epoch date window line — a shadow.log line
#   H at qat idle — human.tsv's header (when the snapshot was written, the last queue, 1 = nothing else to run)
#   I kind key step since reason todo url title — a row of human.tsv or of archive.parked (attention.sh attn_items)
AP_LIB="$HERE/autopilot"
autopilot_part() {
  [ -f "$SD/autopilot.conf" ] && [ -z "$export" ] && [ -f "$AP_LIB/config.sh" ] && [ -f "$AP_LIB/limits.sh" ] || return 0
  ( autopilot_records ) 2>/dev/null | LC_ALL=C awk -F'\t' "$AWK_LIB$AUTOPILOT_AWK"
}

autopilot_records() {
  AP_HOME=${REGENT_AUTOPILOT_HOME:-${HOME:-/tmp}/.cache/regent/autopilot}
  . "$AP_LIB/config.sh" && . "$AP_LIB/limits.sh" || exit 0
  pd="$AP_HOME/$project-$(pwd | cksum | cut -d' ' -f1)"
  sd="$AP_HOME/shadow/${pd##*/}"
  tab=$(printf '\t')
  # config_load sets CFG_* in this shell: the ERROR lines of an invalid file come from a second, captured run
  if config_load >/dev/null; then
    # the machine-wide budgets of the secrets file: only these two names are read from it (as config_load_env:
    # an explicit environment wins, a project's own env file never sets them)
    for v in REGENT_BUDGET_FIVE_HOUR_USD REGENT_BUDGET_WEEKLY_USD; do
      [ -z "${!v:-}" ] && [ -f "$AUTOPILOT_ENV_FILE" ] || continue
      val=$(sed -n "s/^\(export \)\{0,1\}$v=//p" "$AUTOPILOT_ENV_FILE" | head -n 1 | sed -e 's/\r$//' -e "s/^[\"']//" -e "s/[\"']\$//")
      [ -n "$val" ] && printf -v "$v" '%s' "$val"
    done
    now=$(ap_now)
    if in_window "$now"; then phase=window; elif [ "$CFG_SCHEDULE_OUTSIDE" = reduced ]; then phase=outside; else phase=off; fi
    wb=$(window_bounds "$now") || wb="0 0"
    printf 'E\t1\t\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$CFG_ENABLED" "$CFG_AUTONOMY" "$CFG_MODE" "$CFG_SCHEDULE_WINDOW" \
      "$CFG_SCHEDULE_DAYS" "$CFG_SCHEDULE_OUTSIDE" "$phase" "${wb% *}" "${wb#* }"
    # the stop of the phase a tick would run in: off (outside the window, no reduced work) waits for the window's own
    lp=$phase; [ "$lp" = off ] && lp=window
    # inside the window with what only a tick may do (limits.expire, limits.weekly_expire = step)
    xt=""; [ "$phase" = window ] && xt=1
    AUTOPILOT_PHASE=$lp REGENT_AUTOPILOT_EXPIRE=$xt limits_check
    set -- $(_ledger_sums)
    _budgets
    printf 'B\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$B5" "$B7" "$LIMITS_REMAINING" "$LIMITS_REASON" "$LIMITS_UNTIL"
    wx=""
    AUTOPILOT_PHASE=$lp REGENT_AUTOPILOT_EXPIRE=$xt limits_weekly_expiring && [ "$phase" != off ] && wx=$CFG_LIMITS_WEEKLY_EXPIRE
    _snap_read && printf 'N\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$SNAP_WRITTEN" "$SNAP_FH_USED" "$SNAP_FH_RESET" \
      "$CFG_LIMITS_FIVE_HOUR_STOP" "$SNAP_SD_USED" "$SNAP_SD_RESET" "$WEEKLY_STOP" "$wx"
  else
    printf 'E\t0\t%s\n' "$(config_load | head -n 1 | tr '\t' ' ')"
  fi
  [ -e "$AP_HOME/STOP" ] && printf 'S\t%s\n' "$(head -n 1 "$AP_HOME/STOP" 2>/dev/null | tr '\t' ' ')"
  [ -f "$pd/lock/owner" ] && read -r h p e < "$pd/lock/owner" 2>/dev/null && printf 'K\t%s\t%s\n' "$h" "$e"
  for w in "$pd"/wt/*; do [ -d "$w" ] && printf 'W\t%s\n' "${w##*/}"; done
  [ -f "$AP_HOME/ticks.log" ] && awk -v p="$project" '$2 == p { t = $1; sub(/^[^ ]+ [^ ]+ /, ""); gsub(/\t/, " "); l[++n] = t "\t" $0 }
    END { for (i = (n > 20 ? n - 19 : 1); i <= n; i++) print "L\t" l[i] }' "$AP_HOME/ticks.log"
  [ -f "$sd/state.tsv" ] && sed "s/^/Y$tab/" "$sd/state.tsv"
  [ -f "$sd/shadow.log" ] && sed "s/^/Z$tab/" "$sd/shadow.log"
  # what waits for a person: the snapshot of the last live tick (attention.sh readers over human.tsv and
  # archive.parked) — never the tracker
  if [ -f "$AP_LIB/attention.sh" ] && . "$AP_LIB/attention.sh"; then
    h=$(attn_header "$pd"); [ -z "$h" ] || printf 'H\t%s\n' "$h"
    attn_items "$pd" | sed "s/^/I$tab/"
  fi
  return 0
}

# The autopilot records → `,"autopilot":{…}`. The shadow plan is the last window of shadow.log (its window column):
# the steps its ticks assumed done in order (SHADOW lines), its ticks, its limit blocks by reason; and per issue of
# state.tsv the step the next shadow tick would pick — shadow_next of scripts/autopilot/shadow.sh without the
# tracker (the size and autonomy of the issue's last PICK line; a spec-review waits for regent-approved).
AUTOPILOT_AWK='
function num(v) { return (v ~ /^[0-9]+(\.[0-9]+)?$/) ? v + 0 : 0 }
function int0(v) { return (v ~ /^[0-9]+$/) ? v + 0 : 0 }
function clean(s) { gsub(/[[:cntrl:]]/, " ", s); return s }
function field(l, k,   a, n, i) { n = split(l, a, " "); for (i = 1; i <= n; i++) if (index(a[i], k "=") == 1) return substr(a[i], length(k) + 2); return "" }
$1 == "E" {
  ok = $2 + 0; er = $3; AUT = $5
  if (ok) cfg = sprintf(",\"enabled\":%s,\"autonomy\":%s,\"mode\":%s,\"window\":%s,\"days\":%s,\"outside\":%s,\"phase\":%s,\"wnext\":[%d,%d]", \
    ($4 == "true" ? "true" : "false"), q($5), q($6), q($7), q($8), q($9), q($10), int0($11), int0($12))
  next
}
$1 == "S" { stop = q(clean($2)); next }
$1 == "K" { lock = sprintf("[%s,%d]", q(clean($2)), int0($3)); next }
$1 == "W" { wt = wt (wt == "" ? "" : ",") q($2); next }
$1 == "B" { bud = sprintf("{\"h5\":%.2f,\"d7\":%.2f,\"b5\":%.2f,\"b7\":%.2f,\"left\":%.2f,\"reason\":%s,\"until\":%d}", num($2), num($3), num($4), num($5), num($6), q($7), int0($8)); next }
$1 == "N" { snap = sprintf("{\"at\":%d,\"h5\":%s,\"h5r\":%d,\"h5stop\":%d,\"d7\":%s,\"d7r\":%d,\"d7stop\":%d%s}", int0($2), ($3 == "" ? "null" : num($3)), int0($4), int0($5), ($6 == "" ? "null" : num($6)), int0($7), int0($8), ($9 == "" ? "" : ",\"d7x\":" q($9))); next }
$1 == "L" { tk = tk (tk == "" ? "" : ",") "[" q(clean($2)) "," q(clean($3)) "]"; next }
$1 == "H" { hu = sprintf("\"at\":%d,\"qat\":%d,\"idle\":%d", int0($2), int0($3), (int0($4) ? 1 : 0)); next }
$1 == "I" {
  # a link only for https; every text through clean() and q() (the page escapes it again)
  u = $8; if (u !~ /^https:\/\/[^ "<>\\]+$/) u = ""
  hi = hi (hi == "" ? "" : ",") sprintf("[%s,%s,%s,%d,%s,%s,%s,%s]", q(clean($2)), q(clean($3)), q(clean($4)), int0($5), q(clean($6)), q(clean($7)), q(u), q(clean($9)))
  nh++; next
}
$1 == "Y" { k = $2; if (!(k in ylast)) yo[++ny] = k; ych[k] = $3; ylast[k] = $4; if ($4 == "apply") yap[k]++; next }
$1 == "Z" {
  zl[++nz] = $5; zw[nz] = $4; zt[nz] = int0($2)
  if ($5 ~ /^PICK /) { split($5, a, " "); s = field($5, "size"); if (s != "") zsize[a[2]] = s; s = field($5, "autonomy"); if (s != "") zaut[a[2]] = s }
  next
}
END {
  if (ok) {
    for (i = 1; i <= nz; i++) if (zw[i] == zw[nz]) {
      if (!first) first = zt[i]
      last = zt[i]
      split(zl[i], a, " ")
      if (a[1] == "TICK") ticks++
      else if (a[1] == "SHADOW") { e = num(substr(field(zl[i], "est"), 1)); st = st (st == "" ? "" : ",") sprintf("[%s,%s,%.2f]", q(clean(a[2])), q(clean(a[3])), e); est += e }
      else if (a[1] == "BLOCK") { if (!(a[2] in bn)) bo[++nb] = a[2]; bn[a[2]]++ }
    }
    for (i = 1; i <= nb; i++) bl = bl (i > 1 ? "," : "") "[" q(clean(bo[i])) "," bn[bo[i]] "]"
    for (i = 1; i <= ny; i++) {
      k = yo[i]; l = ylast[k]; n = (zsize[k] == "S") ? 2 : (zsize[k] == "L") ? 10 : 6; au = (zaut[k] != "") ? zaut[k] : AUT
      nx = (l == "triage" || l == "") ? "propose" : (l == "propose") ? (au == "spec" ? "spec-review" : "apply") : (l == "spec-review") ? "approve" : \
        (l == "approve") ? "apply" : (l == "apply") ? (yap[k] < n ? "apply" : "verify") : (l == "verify") ? "deliver" : ""
      if (nx == "") continue
      nt = (nx == "apply") ? sprintf("task %d of %d", yap[k] + 1, n) : (nx == "approve") ? "once the issue has regent-approved" : ""
      nxt = nxt (nxt == "" ? "" : ",") "[" q(clean(k)) "," q(clean(ych[k])) "," q(nx) "," q(nt) "]"
    }
    if (nz || ny) sh = sprintf("{\"window\":%s,\"from\":%d,\"to\":%d,\"ticks\":%d,\"steps\":[%s],\"est\":%.2f,\"blocked\":[%s],\"next\":[%s]}", \
      q(nz ? clean(zw[nz]) : ""), first, last, ticks, st, est, bl, nxt)
  }
  printf ",\"autopilot\":{\"ok\":%s,\"error\":%s%s,\"stop\":%s,\"lock\":%s,\"budget\":%s,\"snap\":%s,\"wt\":[%s],\"ticks\":[%s],\"shadow\":%s", \
    (ok ? "true" : "false"), q(clean(er)), cfg, (stop == "" ? "null" : stop), (lock == "" ? "null" : lock), (bud == "" ? "null" : bud), \
    (snap == "" ? "null" : snap), wt, tk, (sh == "" ? "null" : sh)
  if (hu != "" || nh) printf ",\"human\":{%s,\"items\":[%s]}", (hu == "" ? "\"at\":0,\"qat\":0,\"idle\":0" : hu), hi
  # the path of the config file for the page, only outside the default SDD directory (the page names ai/autopilot.conf)
  if (ENVIRON["SD"] != "ai") printf ",\"conf\":%s", q(ENVIRON["SD"] "/autopilot.conf")
  printf "}"
}'

# data.js is rewritten only when the data changed — the page re-renders only then. $1: full (a run by hand, the
# start hook) or quick (a hook tick, a --watch tick) — what the archive part checks and whether branches() runs.
build() {
  bmode=$1
  # who wrote last: a data.js without "writer" over a board this version wrote before was rewritten by an older
  # plugin (older = when we noticed, kept in .older); this version's stamp goes in after the check
  older=""; wmiss=0
  if [ -z "$export" ]; then
    if [ -f "$out/data.js" ]; then
      hd=""; IFS= read -r -n 300 hd < "$out/data.js"
      case "$hd" in *'"writer":"'*) ;; *) wmiss=1 ;; esac
    fi
    if [ "$wmiss" = 1 ] && [ -f "$out/.writer" ]; then
      date +%s > "$out/.older.tmp.$$" && mv -f "$out/.older.tmp.$$" "$out/.older"
    fi
    older=$(cat "$out/.older" 2>/dev/null)
    case "$older" in ''|*[!0-9]*) older="" ;; esac
    [ -z "$older" ] || [ $(( $(date +%s) - older )) -lt "$OLDER_TTL" ] || older=""
    writer_stamp "$out/.writer"
  fi
  # the scripts first: a page reloaded during the build never finds a newer index.html without them
  for f in $PAGE_FILES; do
    cmp -s "$HERE/../templates/$f" "$out/$f" || cp "$HERE/../templates/$f" "$out/$f"
  done
  cmp -s "$TEMPLATE" "$out/index.html" || cp "$TEMPLATE" "$out/index.html"
  archive_part "$1"
  rm -rf "$out/.active.new" "$out/.specs.new" "$out/.index"
  mkdir -p "$out/.active.new" "$out/active" "$out/.specs.new" "$out/specs"
  {
    manifest_active | OUT="$out" IDLE="$IDLE" EXPORT="$export" ROOT="$root" EDITOR_LINK="$EDITOR_LINK" TICKET_URL="$TICKET_URL" \
      awk -F'\t' "$AWK_LIB$CHANGE_AWK"
    # the files of the active changes and of the main specs are in place before data.js names their signatures
    sync_files active .asums sigs
    sync_files specs .ssums ssigs
    printf ',"archive":['
    cat "$out/.archive"
    printf ']'
    autopilot_part
    [ -z "$older" ] || printf ',"older":%s' "$older"
  } > "$out/.body.new"
  if [ -f "$out/data.js" ] && [ "$wmiss" = 0 ] && cmp -s "$out/.body.new" "$out/.body"; then
    rm -f "$out/.body.new"
    index_maybe same
    return 0
  fi
  sig=$(cksum < "$out/.body.new" | cut -d' ' -f1)
  {
    # A tab opened before this layout (summaries here, files in active/) runs the old page, which cannot read
    # it: the guard makes that tab reload itself — index.html was replaced above, before this file.
    printf 'window.regentActive||location.reload();window.regentBoard({"generated":"%s","sig":"%s","writer":"%s",' "$(date '+%Y-%m-%d %H:%M:%S')" "$sig" "${MY_VER:-?}"
    cat "$out/.body.new"
    printf '});\n'
  } > "$out/data.js.tmp" && mv -f "$out/data.js.tmp" "$out/data.js"
  mv -f "$out/.body.new" "$out/.body"
  index_maybe changed
}

# The snapshot (--export): index.html with its <script src> files inlined, and before the page's own script the data
# — data.js and every file of active/, archive/ and specs/ as a function in window.regentSnapshot, which the page
# runs instead of loading the file (loadScript, load) and never polls. Text in an inline <script> must not close it:
# in the data every "<" sits inside a JSON string and becomes \u003c; in the page files "<!--" and "</script"
# become \x3C!-- and \x3C/script (they stand in comments, strings and regular expressions only).
export_page() {
  set --
  for f in "$out"/data.js "$out"/active/*.js "$out"/archive/*.js "$out"/specs/*.js; do [ -f "$f" ] && set -- "$@" "$f"; done
  while IFS= read -r l; do
    case "$l" in
      '<script src="'*'"></script>')
        f=${l#'<script src="'}; f=${f%'"></script>'}
        printf '<script>\n'
        sed -e 's#<!--#\\x3C!--#g' -e 's#</\([sS][cC][rR][iI][pP][tT]\)#\\x3C/\1#g' "$out/$f"
        printf '</script>\n' ;;
      '<script>')
        printf '<script>\n'
        awk "$AWK_LIB"'
          FNR == 1 { if (NR > 1) print "};"; k = substr(FILENAME, length(o) + 1); print "window.regentSnapshot[" q(k) "]=function(){" }
          { print }
          END { if (NR) print "};" }' o="$out/" "$@" | { printf 'window.regentSnapshot={};\n'; sed 's/</\\u003c/g'; }
        printf '</script>\n%s\n' "$l" ;;
      *) printf '%s\n' "$l" ;;
    esac
  done < "$out/index.html"
}

open_board() {
  f="$out/index.html"
  case "$(uname -s)" in
    Darwin) open "$f" ;;
    MINGW*|MSYS*|CYGWIN*) explorer.exe "$(cygpath -w "$f")" ;;
    *) if command -v wslview >/dev/null 2>&1; then wslview "$f"
       elif command -v xdg-open >/dev/null 2>&1; then xdg-open "$f" >/dev/null 2>&1 &
       else echo "INFO  no browser opener found — open the file by hand"; fi ;;
  esac
  return 0
}

# Hook builds: several sessions of one project share the board, so one builds at a time; a request that
# arrives during a build leaves .pending and the running build goes once more — a full one when a "start" asked
# (.pending says full; a later quick request keeps that). A killed build's lock
# expires after 5 minutes.
if [ -n "$hook" ]; then
  # a newer plugin wrote this board last: nothing, silently (no tracker, no network: only this file is read)
  newer_writer "$out/.writer" && exit 0
  if [ "$hook" = tool ] && [ -f "$out/.hook-at" ]; then
    last=$(cat "$out/.hook-at" 2>/dev/null)
    [ $(( $(date +%s) - ${last:-0} )) -lt $TOOL_INTERVAL ] && exit 0
  fi
  date +%s > "$out/.hook-at"
  lock="$out/.lock"
  [ -d "$lock" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +5 2>/dev/null)" ] && rmdir "$lock" 2>/dev/null
  if ! mkdir "$lock" 2>/dev/null; then
    if [ "$hook" = start ]; then echo full > "$out/.pending"; else touch "$out/.pending"; fi
    exit 0
  fi
  trap 'rmdir "$lock" 2>/dev/null' EXIT
  mode=quick
  [ "$hook" = start ] && mode=full
  while :; do
    rm -f "$out/.pending"
    build "$mode" >/dev/null 2>&1
    [ -f "$out/.pending" ] || break
    mode=quick
    [ "$(cat "$out/.pending" 2>/dev/null)" = full ] && mode=full
  done
  exit 0
fi

# a build by hand over a board a newer plugin wrote last: nothing written, the INFO line and the board's path
if [ -z "$export" ] && newer_writer "$out/.writer"; then
  writer_note "$out/.writer"
  echo "Board: $out/index.html"
  exit 0
fi
build full
if [ -n "$export" ]; then
  export_page > "$out/snapshot.html" && mv -f "$out/snapshot.html" "$export" 2>/dev/null \
    || { echo "ERROR cannot write $export"; exit 2; }
  echo "Snapshot: $export"
  exit 0
fi
board="$out/index.html"
command -v cygpath >/dev/null 2>&1 && board=$(cygpath -w "$board")
echo "Board: $board"
[ $open -eq 1 ] && open_board
if [ "$watch" -gt 0 ]; then
  echo "Watching $SD/ every ${watch}s — Ctrl-C to stop"
  trap 'exit 0' INT TERM
  while :; do
    sleep "$watch"
    # a newer plugin took the board over: this loop leaves it (once an INFO line) and builds again when it is gone
    if newer_writer "$out/.writer"; then
      [ "${wnote:-0}" = 1 ] || { writer_note "$out/.writer"; wnote=1; }
      continue
    fi
    wnote=0
    build quick
  done
fi
exit 0
