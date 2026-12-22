#!/usr/bin/env bash
# usage.sh — Claude Code usage of SDD changes, measured from the session transcripts (read-only for the project).
#
# Reads <transcripts>/<session>.jsonl and <session>/subagents/*.jsonl (+ *.meta.json for the agent type) of every
# transcript directory of the project: its own, that of each live git worktree (exactly), and each one named after
# an autopilot worktree, <AP>/<project>-<cksum of the root>/wt/<name> (AP: REGENT_AUTOPILOT_HOME) — see trx_dirs.
# A /regent:<command> starts a run; the run belongs to the change its arguments name — or, when they name
# none (/regent:bugfix <description>), to the change directory its Write/Edit/Bash calls touched most — and
# the session's prompts after it belong to the same run until the next /regent: command. Calls are deduplicated by
# message.id; a subagent counts towards the prompt that launched it. Per run: Regent version (from the
# skill's plugin path, else the version the session started with — ~/.cache/regent/versions/<project>/<session>,
# written by the SessionStart hook run-version.sh), active time (prompt → its last call), prompts, and per model ×
# effort × agent the calls and tokens (input, cache write 5m/1h, cache read, output). Cost = tokens × the price list — an
# API-equivalent estimate; Claude Code does not record the billed amount. The price list is the newer (by as-of)
# of the one scripts/pricing-fetch.sh keeps in ~/.cache/regent/pricing.tsv and the shipped scripts/pricing.tsv.
#
# Usage (in the project root):
#   usage.sh <change>         markdown for ai/changes/<change>/usage.md
#   usage.sh --shared <change>  the same without active time and run start times — the variant /regent:archive
#                             commits (REGENT_USAGE_MD=1): with the commit author they would be a per-person work log
#   usage.sh --tsv            records for scripts/dashboard.sh:
#                             R run change command regent session start end active prompts agent   (epoch seconds;
#                               end: the run's last call, agent: the agent type that made it — main or a subagent's)
#                             M run model effort agent calls input cw5m cw1h cache_read output cost_usd agent_runs
#                               (agent_runs: the subagents of this agent type the run launched, each counted once
#                               however often it was resumed within the run — 0 for main; "-" when the session was
#                               parsed by an older version and its transcript is gone, so it cannot be counted)
#   usage.sh --opt-in         prints 1 when usage.md is opted in (REGENT_USAGE_MD, else the usage_md plugin option), else 0
# Options: --cache DIR (parsed sessions; default: the board's usage-cache, ~/.cache/regent/boards/<project>-<sum>/)
# — only what was appended to a transcript since the last run is parsed (a stamp per directory); a parsed session stays
# after Claude Code deletes it. One session id in several directories is one session: the newer file.
# Environment: REGENT_TRANSCRIPTS — one transcript directory, exactly: no worktree discovery (default: those above);
# CLAUDE_CONFIG_DIR, REGENT_AUTOPILOT_HOME — where the transcripts and the autopilot worktrees are.
# Exit code: 0 = OK, 2 = wrong usage, 3 = no run of <change> in the transcripts.

set -u
# the parsed-session cache (commands, their arguments, token counts) is readable by the user only
umask 077
# Numbers with a dot decimal separator whatever the user's locale — pl_PL would print "0,04" and break
# the price parsing. LC_ALL overrides LC_NUMERIC, so it is split up first (the character set stays).
if [ -n "${LC_ALL:-}" ]; then export LC_CTYPE="$LC_ALL"; unset LC_ALL; fi
export LC_NUMERIC=C
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/regent-options.sh"
# the SDD directory (dir in .claude/regent.conf, default ai): the change directories below it; for PARSE_AWK, which finds
# them in the transcripts, as a regex (SDRE, either slash, "." literal) and its segment count (SDN)
. "$HERE/lib/regent-conf.sh"
SD=$(conf_dir 2>/dev/null)
SDRE=$(printf '%s' "$SD" | sed -e 's/[.]/[.]/g' -e 's#/#[\\\\/]+#g')
SDN=$(printf '%s' "$SD" | awk -F/ '{ print NF }')
export SDRE SDN
PRICES="$HERE/pricing.tsv"
# the list scripts/pricing-fetch.sh refreshes daily wins when it is at least as new as the shipped one
asof_of() { sed -n 's/^# as-of[[:space:]]*//p' "$1" 2>/dev/null | head -n 1; }
FETCHED=${REGENT_PRICING_CACHE:-${HOME:-/tmp}/.cache/regent/pricing.tsv}
fetch=$(opt_value REGENT_PRICING_FETCH pricing_fetch)
if [ "${fetch:-1}" != 0 ] && [ -s "$FETCHED" ] && grep -q '^claude-' "$FETCHED" 2>/dev/null; then
  a=$(asof_of "$FETCHED"); b=$(asof_of "$PRICES")
  [ -n "$a" ] && ! [[ "$a" < "$b" ]] && PRICES=$FETCHED
fi

usage() { sed -n '2,34p' "$0" | sed -E 's/^# ?//'; exit 2; }

change=""
mode=md
cache=""
shared=0
while [ $# -gt 0 ]; do
  case "$1" in
    --tsv) mode=tsv; shift ;;
    --shared) shared=1; shift ;;
    --cache) [ $# -ge 2 ] || usage; cache=$2; shift 2 ;;
    --opt-in) v=$(opt_value REGENT_USAGE_MD usage_md); [ "$v" = 1 ] && echo 1 || echo 0; exit 0 ;;
    -*) usage ;;
    *) [ -z "$change" ] || usage; change=$1; shift ;;
  esac
done
[ "$mode" = tsv ] || [ -n "$change" ] || usage
[ -d "$SD" ] || { echo "ERROR no $SD/ directory — run in the SDD project root"; exit 2; }

project=$(basename "$(pwd)")
if [ -z "$cache" ]; then
  # the board's cache (scripts/dashboard.sh): the hooks keep it current, and it outlives deleted transcripts
  sum=$(pwd | cksum | cut -d' ' -f1)
  boards=$(opt_value REGENT_BOARDS boards_dir)
  cache="${boards:-${HOME:-/tmp}/.cache/regent/boards}/$project-$sum/usage-cache"
fi
mkdir -p "$cache" 2>/dev/null || { echo "ERROR cannot create $cache"; exit 2; }

# Claude Code names a project's transcript directory after its path, every non-alphanumeric character a "-"
# (on Windows the path is C:\... — `pwd -W` in Git Bash): proj_key in lib/regent-options.sh.
# TRXS: the transcript directories, one per line, as many as exist — the project's own (OWN); that of every live
# git worktree (exactly, so a project "app-2" is not "app"); and every directory of <config>/projects/ named
# after a directory of the autopilot (scripts/autopilot.sh): <AP>/<project>-<cksum of the root>/wt/<worktree>,
# the prefix up to the worktree name includes the cksum, so another project's never matches. A worktree's name
# gives APNAMES, the change names of worktrees that are gone ("-archive-" and "-triage" sessions included).
# REGENT_TRANSCRIPTS is one directory, exactly: no discovery.
slug_of() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }
trx_dirs() {
  OWN=${REGENT_TRANSCRIPTS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(proj_key)}
  TRXS=""; APNAMES=""; WTS=""; ROOTS=""
  seen="|"
  trx_add() { [ -d "$1" ] || return 0; case "$seen" in *"|$1|"*) ;; *) seen="$seen$1|"; TRXS="$TRXS$1
" ;; esac; }
  trx_add "$OWN"
  [ -z "${REGENT_TRANSCRIPTS:-}" ] || return 0
  base=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects
  WTS=$(git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
  root=$(printf '%s\n' "$WTS" | head -n 1)
  [ -n "$root" ] && [ -d "$root" ] || root=$(pwd)
  # the root as the runner saw it (`pwd`, logical) and as Claude Code does (physical)
  rp=$(cd "$root" && pwd -P)
  ROOTS=$(cd "$root" && { pwd; pwd -P; pwd -W 2>/dev/null; })
  [ "$(pwd -P)" = "$rp" ] && ROOTS=$(printf '%s\n%s\n' "$ROOTS" "$(pwd)")
  while IFS= read -r w; do [ -n "$w" ] && trx_add "$base/$(slug_of "$w")"; done <<EOF_WTS
$WTS
EOF_WTS
  ap=${REGENT_AUTOPILOT_HOME:-${HOME:-/tmp}/.cache/regent/autopilot}
  aps=$(printf '%s\n' "$ap"; cd "$ap" 2>/dev/null && { pwd -P; pwd -W 2>/dev/null; })
  prefixes="|"; projdirs=$(ls "$base" 2>/dev/null)
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    sum=$(printf '%s\n' "$r" | cksum | cut -d' ' -f1)
    while IFS= read -r a; do
      [ -n "$a" ] || continue
      p=$(slug_of "$a/${r##*/}-$sum/wt/")
      case "$prefixes" in *"|$p|"*) continue ;; esac
      prefixes="$prefixes$p|"
      for n in $projdirs; do
        case "$n" in
          "$p"?*)
            trx_add "$base/$n"
            n=${n#"$p"}; n=${n#-archive-}
            case "$n" in -*|"") ;; *) APNAMES="$APNAMES$n
" ;; esac ;;
        esac
      done
    done <<EOF_APS
$aps
EOF_APS
  done <<EOF_ROOTS
$ROOTS
EOF_ROOTS
}
trx_dirs
# The Regent version each session started with, recorded by the SessionStart hook run-version.sh under the same
# key — the fallback when the skill's path holds no version (a directory marketplace, --plugin-dir, a sha cache).
# Per directory: the S record of a session names it; this is the project's own.
VERS=${HOME:-/tmp}/.cache/regent/versions/${OWN##*/}

# --- parse: sessions changed since the last run → $cache/<session>.tsv ----------------------------------
# S run command args regent session start end active prompts last-agent | M run model effort agent calls in cw5m cw1h cr out agent-runs
# (agent-runs: the subagent transcripts of the row's run and agent type — one per subagent however often it was
# resumed; a subagent that called more than one model or effort counts in the row it called first)
#
# Incremental: next to the .tsv a session keeps <session>.state — per transcript file (the session's own and
# each subagent's) the bytes already parsed, and everything the parser carries from line to line (runs, prompts,
# message ids seen, counters per file and prompt). The next parse reads only what was appended (tail -c) and
# writes the same .tsv a parse from the start would: calls are counted per prompt and file, and given to a
# run and an agent only when the .tsv is written, so the order in which the files grow does not matter. From the start again when the state does not fit the files: one is
# shorter than its offset, does not hold the remembered end of the last parsed line at that offset (replaced),
# or is gone. A last line without its newline is still being written: it is left for the next parse.
#
# Input: the sessions to parse, tab-separated — "S session versions-dir", then per file "F rel size path" (rel: empty for
# the session's own transcript, which comes first, else the subagent's file name; size from one wc -c).
PARSE_AWK='
function val(l, k,   n) {
  if (!match(l, "\"" k "\":\"[^\"]*\"")) return ""
  n = length(k) + 4
  return substr(l, RSTART + n, RLENGTH - n - 1)
}
function num(l, k,   n) {
  if (!match(l, "\"" k "\":[0-9]+")) return 0
  n = length(k) + 3
  return substr(l, RSTART + n, RLENGTH - n) + 0
}
function epoch(t,   y, m, d, a, yy, mm) {
  y = substr(t, 1, 4) + 0; m = substr(t, 6, 2) + 0; d = substr(t, 9, 2) + 0
  a = (m <= 2); yy = y - a; mm = m + 12 * a - 3
  return (d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 719469) * 86400 \
    + substr(t, 12, 2) * 3600 + substr(t, 15, 2) * 60 + substr(t, 18, 2)
}
# a path as one word of the tail command (\047 is the single quote)
function shq(s,   o, i) {
  o = ""
  while ((i = index(s, "\047")) > 0) { o = o substr(s, 1, i - 1) "\047\\\047\047"; s = substr(s, i + 1) }
  return "\047" o s "\047"
}
function agentof(i,   mf, ml, a) {
  if (frel[i] == "") return "main"
  mf = fpath[i]; sub(/\.jsonl$/, ".meta.json", mf); a = ""
  if ((getline ml < mf) > 0) a = val(ml, "agentType")
  close(mf)
  return a == "" ? "subagent" : a
}
# One transcript line. State of the file being read: rel, sub_ (a subagent), pid (its last promptId) and, in
# the session transcript, cur (the run of the last /regent: command).
function line(l,   user, meta, cmd, args, t, v, u, s, w, n, seg, c, id, model, e, us, cc, h1, k) {
  # a record led by another type is no message: api-request-blob (seen in Claude Code 2.1.323) repeats
  # a request message, a /regent: command included — it would list the run a second time
  if (l ~ /^\{"type":"/ && l !~ /^\{"type":"(user|assistant)"/) return
  if (index(l, "\"promptId\":\"")) pid = val(l, "promptId")
  user = index(l, "\"role\":\"user\"") && !index(l, "\"tool_use_id\"")
  if (!sub_ && user) {
    meta = index(l, "\"isMeta\":true")
    if (match(l, /<command-name>\/regent:[a-z-]+<\/command-name>/)) {
      cmd = substr(l, RSTART + 14, RLENGTH - 29)
      args = ""
      if (match(l, /<command-args>[^<]*<\/command-args>/)) args = substr(l, RSTART + 14, RLENGTH - 29)
      gsub(/\\[nt]/, " ", args); gsub(/[\t"]/, " ", args)
      cur = sess ":" pid; rcmd[cur] = cmd; rargs[cur] = args; nrun[++nr] = cur
      t = val(l, "timestamp"); if (t != "") rts[cur] = epoch(t)
    }
    if (cur != "" && meta && rver[cur] == "" && match(l, /[\\\/]regent[\\\/]+[0-9]+\.[0-9]+\.[0-9]+[\\\/]+skills[\\\/]/)) {
      v = substr(l, RSTART, RLENGTH); gsub(/[^0-9.]/, "", v); rver[cur] = v
    }
    if (cur != "" && !meta && pid != "" && !(pid in prun)) {
      prun[pid] = cur; rprompts[cur]++
      t = val(l, "timestamp"); if (t != "") pstart[pid] = epoch(t)
    }
    return
  }
  if (!index(l, "\"role\":\"assistant\"") || !(u = index(l, "\"usage\":{"))) return
  # a prompt answered in the session transcript before a run took it stays outside every run; one opened by
  # meta lines only (the hand-back of a background subagent) counts as no prompt, but its calls are work of the run
  if (!sub_ && !(pid in prun)) prun[pid] = (pid == "" ? "" : cur)
  # change directories the prompt writes to (one line per content block, so before the message.id dedup)
  if (index(l, "\"type\":\"tool_use\"") && l ~ /"name":"(Write|Edit|MultiEdit|NotebookEdit|Bash)"/) {
    s = l
    while (match(s, ENVIRON["SDRE"] "[\\\\/]+changes[\\\\/]+[A-Za-z0-9._-]+([\\\\/]+[A-Za-z0-9._-]+)?")) {
      w = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
      gsub(/[\\\/]+/, "/", w); n = split(w, seg, "/"); c = seg[ENVIRON["SDN"] + 2]
      if (c == "archive") { if (n < ENVIRON["SDN"] + 3) continue; c = seg[ENVIRON["SDN"] + 3]; sub(/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-/, "", c) }
      k = rel SUBSEP pid SUBSEP c
      if (!(k in touch)) tkeys[++nt] = k
      touch[k]++
    }
  }
  if (!match(l, /"id":"msg_[^"]*"/)) return
  id = substr(l, RSTART + 6, RLENGTH - 7)
  if (id in seen) return
  seen[id] = 1
  model = val(l, "model")
  if (model == "" || model ~ /^</) return
  e = val(l, "perTurnEffort"); if (e == "") e = val(l, "effort"); if (e == "") e = "-"
  us = substr(l, u)
  cc = num(us, "cache_creation_input_tokens"); h1 = num(us, "ephemeral_1h_input_tokens")
  # counted per file and prompt: the run of the prompt and the agent type of the file are read in save()
  k = rel SUBSEP pid SUBSEP model SUBSEP e
  if (!(k in calls)) keys[++nk] = k
  calls[k]++; tin[k] += num(us, "input_tokens"); tc5[k] += cc - h1; tc1[k] += h1
  tcr[k] += num(us, "cache_read_input_tokens"); tout[k] += num(us, "output_tokens")
  t = val(l, "timestamp")
  if (t != "") {
    t = epoch(t)
    if (!(pid in pmin) || t < pmin[pid]) pmin[pid] = t
    # the file of the last call of the prompt (a tie goes to the greater name: the same whatever order the files grow in)
    if (!(pid in pmax) || t > pmax[pid] || (t == pmax[pid] && rel > plrel[pid])) plrel[pid] = rel
    if (!(pid in pmax) || t > pmax[pid]) pmax[pid] = t
  }
}
function reset() {
  split("", foff); split("", fpid); split("", fguard); fcur = ""
  split("", nrun); split("", rcmd); split("", rargs); split("", rver); split("", rts); split("", rprompts)
  split("", prun); split("", pstart); split("", pmin); split("", pmax); split("", plrel); split("", seen)
  split("", tkeys); split("", touch); split("", keys)
  split("", calls); split("", tin); split("", tc5); split("", tc1); split("", tcr); split("", tout)
  nr = nt = nk = 0
}
# <session>.state → the arrays; 0 when there is none or it is not whole (no closing E record, another version)
function load(   f, l, a, k, i, p, whole) {
  f = ENVIRON["CACHE"] "/" sess ".state"; whole = 0
  if ((getline l < f) <= 0 || l != ("V\t" STATE_V)) { close(f); return 0 }
  while ((getline l < f) > 0) {
    split(l, a, "\t")
    if (a[1] == "F") {
      foff[a[2]] = a[3] + 0; fpid[a[2]] = a[4]; if (a[2] == "") fcur = a[5]
      # the guard is the rest of the record: the end of a transcript line, whatever it holds
      p = l; for (i = 0; i < 5; i++) p = substr(p, index(p, "\t") + 1)
      fguard[a[2]] = p
    }
    else if (a[1] == "N") nrun[++nr] = a[2]
    else if (a[1] == "R") { rcmd[a[2]] = a[3]; rargs[a[2]] = a[4]; rver[a[2]] = a[5]; if (a[6] != "-") rts[a[2]] = a[6] + 0; rprompts[a[2]] = a[7] + 0 }
    else if (a[1] == "P") { if (a[3] != "-") prun[a[2]] = substr(a[3], 2); if (a[4] != "-") pstart[a[2]] = a[4] + 0; if (a[5] != "-") { pmin[a[2]] = a[5] + 0; pmax[a[2]] = a[6] + 0; plrel[a[2]] = a[7] } }
    else if (a[1] == "I") seen[a[2]] = 1
    else if (a[1] == "T") { k = a[2] SUBSEP a[3] SUBSEP a[4]; tkeys[++nt] = k; touch[k] = a[5] + 0 }
    else if (a[1] == "M") {
      k = a[2] SUBSEP a[3] SUBSEP a[4] SUBSEP a[5]; keys[++nk] = k
      calls[k] = a[6] + 0; tin[k] = a[7] + 0; tc5[k] = a[8] + 0; tc1[k] = a[9] + 0; tcr[k] = a[10] + 0; tout[k] = a[11] + 0
    }
    else if (a[1] == "E") whole = 1
  }
  close(f)
  return whole
}
# Reads file i from its offset to the last whole line within the size measured before the parse.
# 0 = the state does not fit the file (parse the session from the start).
function readf(i,   path, size, off, cmd, l, g, pos, r, last, upto, tailed) {
  path = fpath[i]; size = fsize[i]; rel = frel[i]
  off = (rel in foff) ? foff[rel] : 0
  if (off > size) return 0
  if (off == size) return 1
  sub_ = (rel != ""); pid = (rel in fpid) ? fpid[rel] : ""
  if (!sub_) cur = fcur
  tailed = (off > 0)
  if (tailed) {
    # from the remembered end of the last parsed line: it must still be there
    g = fguard[rel]
    cmd = "tail -c +" sprintf("%.0f", off - length(g)) " " shq(path)
    if ((cmd | getline l) <= 0 || l != g) { close(cmd); return 0 }
  }
  pos = off; upto = -1
  for (;;) {
    r = tailed ? (cmd | getline l) : (getline l < path)
    if (r <= 0) break
    pos += length(l) + 1
    # beyond the measured size: a line without its newline yet, or written after the measurement
    if (pos > size) break
    line(l); last = l; upto = pos
  }
  close(tailed ? cmd : path)
  if (upto >= 0) { foff[rel] = upto; fguard[rel] = substr(last, length(last) > 64 ? length(last) - 63 : 1) }
  fpid[rel] = pid
  if (!sub_) fcur = cur
  return 1
}
# The Regent version of run r from the records of run-version.sh (VERS/<session>: "<epoch>\t<version>" per
# session start, resume or clear): the last one at or before the command of the run. None of them, a run without
# its command time or no file: "" (unknown). Read once per session; a malformed line is skipped.
function hver(r,   f, l, a, i, v) {
  if (hsess != sess) {
    hsess = sess; hn = 0; split("", ht); split("", hv)
    if ((svers != "" ? svers : ENVIRON["VERS"]) != "") {
      f = (svers != "" ? svers : ENVIRON["VERS"]) "/" sess
      while ((getline l < f) > 0) if (l ~ /^[0-9]+\t[0-9A-Za-z.+-]+$/) { split(l, a, "\t"); ht[++hn] = a[1] + 0; hv[hn] = a[2] }
      close(f)
    }
  }
  v = ""
  if (r in rts) for (i = 1; i <= hn; i++) if (ht[i] <= rts[r]) v = hv[i]
  return v
}
# The .tsv of the session, then its state. A prompt gives its calls to the run that took it; records of
# several files are merged in the order of the files (the session transcript, then the subagents by name) —
# the order a parse from the start meets them in.
function at(v) { return v == "" ? "-" : sprintf("%.0f", v) }
function save(   f, i, j, n, q, r, k, o, kk, list, agent, ract, rstart, rend, rlast, fi, byf, ord, no, sum, c, i5, c5, c1, cr, co, ar, fr) {
  for (r in rts) { rstart[r] = rend[r] = rts[r]; rlast[r] = "" }
  for (q in pmin) {
    if (!(q in prun) || prun[q] == "") continue
    r = prun[q]
    if (!(r in rstart) || pmin[q] < rstart[r]) rstart[r] = pmin[q]
    if (!(r in rend) || pmax[q] > rend[r] || (pmax[q] == rend[r] && plrel[q] > rlast[r])) rlast[r] = plrel[q]
    if (pmax[q] > rend[r]) rend[r] = pmax[q]
    if ((q in pstart) && pmax[q] > pstart[q]) ract[r] += pmax[q] - pstart[q]
  }
  f = ENVIRON["CACHE"] "/" sess ".tsv"; o = ""
  for (j = 1; j <= nt; j++) { split(tkeys[j], kk, SUBSEP); byf[kk[1]] = byf[kk[1]] " " j }
  no = 0
  for (i = 1; i <= nf; i++) {
    n = split(byf[frel[i]], list, " ")
    for (j = 1; j <= n; j++) {
      split(tkeys[list[j]], kk, SUBSEP)
      if (!(kk[2] in prun) || prun[kk[2]] == "") continue
      k = prun[kk[2]] SUBSEP kk[3]
      if (!(k in sum)) ord[++no] = k
      sum[k] += touch[tkeys[list[j]]]
    }
  }
  for (j = 1; j <= no; j++) { split(ord[j], kk, SUBSEP); o = o sprintf("T\t%s\t%s\t%d\n", kk[1], kk[2], sum[ord[j]]) }
  for (i = 1; i <= nf; i++) fi[frel[i]] = i
  for (j = 1; j <= nr; j++) {
    r = nrun[j]
    agent = (rlast[r] in fi) ? agentof(fi[rlast[r]]) : "main"
    # the version from the skill path wins; else the record of the session start (never kept in the state, so a
    # path found by a later parse still wins)
    o = o sprintf("S\t%s\t%s\t%s\t%s\t%s\t%d\t%d\t%d\t%d\t%s\n", r, rcmd[r], rargs[r], (rver[r] != "" ? rver[r] : hver(r)), sess, rstart[r], rend[r], ract[r], rprompts[r], agent)
  }
  split("", byf); split("", ord); no = 0
  for (j = 1; j <= nk; j++) { split(keys[j], kk, SUBSEP); byf[kk[1]] = byf[kk[1]] " " j }
  for (i = 1; i <= nf; i++) {
    n = split(byf[frel[i]], list, " ")
    if (!n) continue
    agent = agentof(i)
    for (j = 1; j <= n; j++) {
      q = keys[list[j]]; split(q, kk, SUBSEP)
      if (!(kk[2] in prun) || prun[kk[2]] == "") continue
      k = prun[kk[2]] SUBSEP kk[3] SUBSEP kk[4] SUBSEP agent
      if (!(k in c)) ord[++no] = k
      c[k] += calls[q]; i5[k] += tin[q]; c5[k] += tc5[q]; c1[k] += tc1[q]; cr[k] += tcr[q]; co[k] += tout[q]
      # one run of a subagent per run that used it, in the first row of that subagent: the rows add up per agent
      if (frel[i] != "" && !((frel[i], prun[kk[2]]) in fr)) { fr[frel[i], prun[kk[2]]] = 1; ar[k]++ }
    }
  }
  for (j = 1; j <= no; j++) {
    k = ord[j]; split(k, kk, SUBSEP)
    o = o sprintf("M\t%s\t%s\t%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n", kk[1], kk[2], kk[3], kk[4], c[k], i5[k], c5[k], c1[k], cr[k], co[k], ar[k])
  }
  printf "%s", o > f; close(f)

  # F rel offset pid cur guard | N run (in order) | R run command args regent command-time prompts
  # P prompt =run start first-call last-call file-of-the-last-call | I message-id | T rel prompt change n | M rel prompt model effort counters
  f = ENVIRON["CACHE"] "/" sess ".state"
  printf "V\t%s\n", STATE_V > f
  for (i = 1; i <= nf; i++) if (frel[i] in foff)
    printf "F\t%s\t%.0f\t%s\t%s\t%s\n", frel[i], foff[frel[i]], fpid[frel[i]], (frel[i] == "" ? fcur : ""), fguard[frel[i]] > f
  for (j = 1; j <= nr; j++) printf "N\t%s\n", nrun[j] > f
  for (r in rcmd) printf "R\t%s\t%s\t%s\t%s\t%s\t%d\n", r, rcmd[r], rargs[r], rver[r], ((r in rts) ? at(rts[r]) : "-"), rprompts[r] > f
  for (q in pmin) if (!(q in prun)) printf "P\t%s\t-\t-\t%s\t%s\t%s\n", q, at(pmin[q]), at(pmax[q]), plrel[q] > f
  for (q in prun) printf "P\t%s\t=%s\t%s\t%s\t%s\t%s\n", q, prun[q], ((q in pstart) ? at(pstart[q]) : "-"), ((q in pmin) ? at(pmin[q]) : "-"), ((q in pmin) ? at(pmax[q]) : "-"), plrel[q] > f
  for (q in seen) printf "I\t%s\n", q > f
  for (j = 1; j <= nt; j++) { split(tkeys[j], kk, SUBSEP); printf "T\t%s\t%s\t%s\t%d\n", kk[1], kk[2], kk[3], touch[tkeys[j]] > f }
  for (j = 1; j <= nk; j++) {
    q = keys[j]; split(q, kk, SUBSEP)
    printf "M\t%s\t%s\t%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\n", kk[1], kk[2], kk[3], kk[4], calls[q], tin[q], tc5[q], tc1[q], tcr[q], tout[q] > f
  }
  # the closing record: a state without it was cut off while written and is not used
  printf "E\n" > f; close(f)
}
function attempt(fromstart,   i, r, have) {
  reset()
  if (!fromstart && !load()) reset()
  for (i = 1; i <= nf; i++) have[frel[i]] = 1
  for (r in foff) if (!(r in have)) return 0
  for (i = 1; i <= nf; i++) if (!readf(i)) return 0
  save()
  return 1
}
function session() { if (nf && !attempt(0)) attempt(1) }
# the version of the state: another one is parsed from the start. 2: no api-request-blob (a state of 1 may list
# a run twice and count a hand-back as a prompt)
BEGIN { FS = "\t"; STATE_V = 2 }
$1 == "S" { if (sess != "") session(); sess = $2; svers = $3; nf = 0; next }
$1 == "F" { nf++; frel[nf] = $2; fsize[nf] = $3 + 0; fpath[nf] = $4; next }
END { if (sess != "") session() }
'

# The version of the .tsv records. A cache of another version drops its stamp: every transcript still there is
# looked at once, and each session parsed before writes its .tsv again from its state (nothing is read again).
# A session whose transcript is gone keeps its old .tsv — resolve marks what that one cannot tell ("-").
# 2: agent runs in the M records. 3: every session parsed again from the start (STATE_V 2: api-request-blob).
CACHE_VERSION=3
parse_changed() {
  if [ "$(cat "$cache/.version" 2>/dev/null)" != "$CACHE_VERSION" ]; then rm -f "$cache/.stamp"; rm -rf "$cache/.stamps"; fi
  touch "$cache/.stamp.new"
  # Arrays, not space-joined strings: the transcript path may hold spaces (HOME=/c/Users/John Smith on Git
  # Bash). Guarded by a count — bash 3.2 with set -u fails on "${a[@]}" of an empty array.
  changed=()
  # Per directory, with a stamp of its own — the project's keeps $cache/.stamp, the others $cache/.stamps/<name>:
  # one stamp for all would skip the sessions of a directory seen for the first time.
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    if [ "$dir" = "$OWN" ]; then stamp="$cache/.stamp"; else stamp="$cache/.stamps/${dir##*/}"; fi
    # Every session, not up to the first one older than the last parse: ls -t of BusyBox sorts by whole seconds, so a
    # newer file of the same second can come after an older one (-nt is a builtin: no process per file).
    # Skip only when the stamp is strictly newer: bash 3.2 (macOS /bin/bash) compares whole seconds, so a
    # session written in the same second as the last parse counts as changed and is looked at again.
    for n in $(ls -t "$dir" 2>/dev/null | grep '\.jsonl$'); do
      [ -f "$stamp" ] && [ "$stamp" -nt "$dir/$n" ] && continue
      changed+=("$dir/$n")
    done
    # a running subagent writes only its own file — check those of the latest sessions
    if [ -f "$stamp" ]; then
      for n in $(ls -t "$dir" 2>/dev/null | grep '\.jsonl$' | head -n 5); do
        d="$dir/${n%.jsonl}/subagents"
        [ -d "$d" ] || continue
        for s in "$d"/*.jsonl; do
          [ -f "$s" ] && [ ! "$stamp" -nt "$s" ] && { changed+=("$dir/$n"); break; }
        done
      done
    fi
  done <<EOF_DIRS
$TRXS
EOF_DIRS
  if [ ${#changed[@]} -gt 0 ]; then
    # a session parsed before (its .state) goes on from its offsets; one seen for the first time is parsed
    # only when it holds a /regent: command. One session id in several directories is one session: the newer file.
    uniq=(); listed="|"
    for m in "${changed[@]}"; do
      s=${m##*/}; s=${s%.jsonl}
      case "$listed" in
        *"|$s|"*)
          for i in "${!uniq[@]}"; do
            u=${uniq[$i]}
            [ "${u##*/}" = "${m##*/}" ] && [ "$m" -nt "$u" ] && uniq[$i]=$m
          done
          continue ;;
      esac
      listed="$listed$s|"
      uniq+=("$m")
    done
    mains=(); fresh=()
    for m in "${uniq[@]}"; do
      s=${m##*/}; s=${s%.jsonl}
      if [ -f "$cache/$s.state" ]; then mains+=("$m"); else fresh+=("$m"); fi
    done
    if [ ${#fresh[@]} -gt 0 ]; then
      while IFS= read -r m; do
        [ -n "$m" ] && mains+=("$m")
      done <<EOF_MAINS
$(grep -l '<command-name>/regent:' "${fresh[@]}" 2>/dev/null)
EOF_MAINS
    fi
    files=(); sess=(); rels=()
    if [ ${#mains[@]} -gt 0 ]; then
      for m in "${mains[@]}"; do
        s=${m##*/}; s=${s%.jsonl}
        files+=("$m"); sess+=("$s"); rels+=("")
        for f in "${m%.jsonl}"/subagents/*.jsonl; do
          [ -f "$f" ] && { files+=("$f"); sess+=("$s"); rels+=("${f##*/}"); }
        done
      done
    fi
    if [ ${#files[@]} -gt 0 ]; then
      # the size of every file from one wc: the parser reads a file up to it and no further
      i=0; recs=""; last=""; tab=$(printf '\t')
      while read -r size f; do
        [ $i -lt ${#files[@]} ] || break
        # a file that went away since the listing: wc has no line for it — try again on the next run
        [ "$f" = "${files[$i]}" ] || { rm -f "$cache/.stamp.new"; return 0; }
        # the session's S record names the versions directory of its transcript directory
        if [ "${sess[$i]}" != "$last" ]; then
          last=${sess[$i]}; vd=${f%/*}
          recs="${recs}S$tab$last$tab${HOME:-/tmp}/.cache/regent/versions/${vd##*/}
"
        fi
        recs="${recs}F$tab${rels[$i]}$tab$size$tab$f
"
        i=$((i + 1))
      done <<EOF_SIZES
$(wc -c "${files[@]}" 2>/dev/null)
EOF_SIZES
      # keep the old stamp when the parse fails, so the next run tries these sessions again.
      # LC_ALL=C: the offsets are bytes, so length() must count bytes in every awk.
      if [ $i -ne ${#files[@]} ] || ! printf '%s' "$recs" | LC_ALL=C CACHE="$cache" VERS="$VERS" awk "$PARSE_AWK"; then
        rm -f "$cache/.stamp.new"; return 0
      fi
    fi
  fi
  # every directory's stamp is the time this parse began
  mkdir -p "$cache/.stamps"
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    if [ "$dir" = "$OWN" ]; then stamp="$cache/.stamp"; else stamp="$cache/.stamps/${dir##*/}"; fi
    touch -r "$cache/.stamp.new" "$stamp"
  done <<EOF_DIRS
$TRXS
EOF_DIRS
  rm -f "$cache/.stamp.new"
  printf '%s\n' "$CACHE_VERSION" > "$cache/.version"
}

# One parse at a time per cache: a board build (the hooks) and /regent:archive may run together, and two
# parsers writing one session's state would mix it. The other parse is given 5 s, then the cache is used as
# it is; the lock of a killed parse expires after 5 minutes.
parse() {
  [ -n "$TRXS" ] || return 0
  lock="$cache/.parse.lock"
  [ -d "$lock" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +5 2>/dev/null)" ] && rmdir "$lock" 2>/dev/null
  tries=0
  until mkdir "$lock" 2>/dev/null; do
    tries=$((tries + 1))
    [ $tries -gt 20 ] && return 0
    sleep 0.25
  done
  trap 'rmdir "$lock" 2>/dev/null' EXIT
  parse_changed
  rmdir "$lock" 2>/dev/null
  trap - EXIT
}

# --- resolve: runs → changes, cost from the price list ---------------------------------------------------
# The change names: the directories of this tree, of every live worktree (the change a worktree is working on is
# not in the root yet) and the names the autopilot's worktree directories carry (a worktree that is gone).
names() {
  { printf '.\n'; printf '%s\n' "$WTS"; } | while IFS= read -r r; do
    [ -n "$r" ] || continue
    for d in "$r/$SD"/changes/*/ "$r/$SD"/changes/archive/*/; do
      [ -d "$d" ] || continue
      d=${d%/}; n=${d##*/}
      [ "$d" = "$r/$SD/changes/archive" ] && continue
      case "$d" in "$r/$SD"/changes/archive/*) case "$n" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-?*) n=${n:11} ;; esac ;; esac
      printf 'N\t%s\n' "$n"
    done
  done
  printf '%s' "$APNAMES" | while IFS= read -r n; do [ -n "$n" ] && printf 'N\t%s\n' "$n"; done
  return 0
}

RESOLVE_AWK='
BEGIN { FS = "\t" }
FILENAME == ENVIRON["PRICES"] {
  if ($1 == "# as-of") asof = $2
  if ($1 !~ /^#/ && NF >= 6) { pin[$1] = $2; pout[$1] = $3; pc5[$1] = $4; pc1[$1] = $5; pcr[$1] = $6 }
  next
}
$1 == "N" { known[$2] = 1; next }
$1 == "T" { if ($3 in known) { tc[$2, $3] = $4; tl[$2] = tl[$2] " " $3 }; next }
$1 == "S" {
  # once per run: a .tsv of an older parse may list a run twice
  if ($2 in srun) next
  srun[$2] = 1
  ch = ""; n = split($4, w, " ")
  for (i = 1; i <= n && ch == ""; i++) if (w[i] in known) ch = w[i]
  # arguments without a change name (/regent:bugfix <description>): the change directory the run wrote to most
  if (ch == "") { best = 0; n = split(tl[$2], w, " "); for (i = 1; i <= n; i++) if (tc[$2, w[i]] > best) { best = tc[$2, w[i]]; ch = w[i] } }
  if (ch == "" || (ENVIRON["ONLY"] != "" && ch != ENVIRON["ONLY"])) next
  keep[$2] = 1
  printf "R\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", $2, ch, $3, $5, $6, $7, $8, $9, $10, $11
  next
}
$1 == "M" && ($2 in keep) {
  m = $3; sub(/\[.*\]$/, "", m); sub(/-20[0-9][0-9][0-9][0-9][0-9][0-9]$/, "", m)
  cost = (m in pin) ? ($7 * pin[m] + $8 * pc5[m] + $9 * pc1[m] + $10 * pcr[m] + $11 * pout[m]) / 1000000 : -1
  # a .tsv of an older version has no agent runs: unknown, not 0
  printf "M\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%.4f\t%s\n", $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, cost, ($12 == "" ? "-" : $12)
}
END { if (asof != "") printf "P\t%s\n", asof }
'

resolve() {
  { names; cat "$cache"/*.tsv 2>/dev/null; } | PRICES="$PRICES" ONLY="$1" awk "$RESOLVE_AWK" "$PRICES" -
}

# --- markdown for usage.md -------------------------------------------------------------------------------
MD_AWK='
BEGIN { FS = "\t" }
function k(n) { return n >= 1000000 ? sprintf("%.1fM", n / 1000000) : n >= 1000 ? sprintf("%.0fk", n / 1000) : n "" }
function dur(s) { s = int(s + 0.5); return s >= 3600 ? int(s / 3600) "h " int((s % 3600) / 60) "m" : s >= 60 ? int(s / 60) "m" : s "s" }
function usd(c) { return c < 0 ? "?" : sprintf("$%.2f", c) }
function date(t,   z, era, doe, yoe, y, doy, mp, d, m) {
  z = int(t / 86400) + 719468; era = int(z / 146097); doe = z - era * 146097
  yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365)
  y = yoe + era * 400; doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100)); mp = int((5 * doy + 2) / 153)
  d = doy - int((153 * mp + 2) / 5) + 1; m = mp < 10 ? mp + 3 : mp - 9; y += (m <= 2)
  return sprintf("%04d-%02d-%02d %02d:%02d", y, m, d, int((t % 86400) / 3600), int((t % 3600) / 60))
}
$1 == "P" { asof = $2; next }
$1 == "R" {
  nr++; rid[nr] = $2; rcmd[$2] = $4; rver[$2] = ($5 == "" ? "?" : $5); rstart[$2] = $7; ract[$2] = $9; rpr[$2] = $10
  if ($5 != "" && !($5 in vs)) { vs[$5] = 1; vers = vers (vers == "" ? "" : "/") $5 }
  tact += $9; tpr += $10; next
}
$1 == "M" {
  nm++; ml[nm] = $0; r = $2
  rc[r] += $6; ri[r] += $7; rw[r] += $8 + $9; rr[r] += $10; ro[r] += $11
  if ($12 < 0) unk[r] = 1; else rcost[r] += $12
  tc += $6; ti += $7; tw += $8 + $9; tr += $10; to += $11; if ($12 >= 0) tcost += $12
}
END {
  printf "# Usage: %s\n\n", ENVIRON["ONLY"]
  printf "Claude Code usage of this change, measured by `scripts/usage.sh` from the session transcripts on this machine.\n"
  printf "A run starts at a `/regent:` command naming the change (or writing to its directory) and takes the session'"'"'s prompts until the next `/regent:` command.\n"
  sh = ENVIRON["SHARED"] == 1
  printf "Cost is an API-equivalent estimate (tokens × the Claude API price list of %s), not a bill.%s\n\n", asof, (sh ? " Shared variant: no active time or start times." : " Times in UTC.")
  printf "| Field | Value |\n|-------|-------|\n"
  printf "| Cost USD | %.2f |\n", tcost
  if (!sh) printf "| Active seconds | %d |\n", tact
  printf "| Runs | %d |\n| Prompts | %d |\n| Calls | %d |\n", nr, tpr, tc
  printf "| Input tokens | %d |\n| Cache write tokens | %d |\n| Cache read tokens | %d |\n| Output tokens | %d |\n", ti, tw, tr, to
  printf "| Regent | %s |\n| Prices | %s |\n\n", (vers == "" ? "?" : vers), asof
  printf "## Runs\n\n|%s Command | Regent |%s Prompts | Calls | Input | Cache write | Cache read | Output | Cost |\n", (sh ? "" : " Started |"), (sh ? "" : " Active |")
  printf "|%s---------|--------|%s---------|-------|-------|-------------|------------|--------|------|\n", (sh ? "" : "---------|"), (sh ? "" : "--------|")
  for (i = 1; i <= nr; i++) {
    r = rid[i]
    printf "|%s `%s` | %s |%s %d | %d | %s | %s | %s | %s | %s%s |\n", (sh ? "" : " " date(rstart[r]) " |"), rcmd[r], rver[r], (sh ? "" : " " dur(ract[r]) " |"), rpr[r], rc[r], k(ri[r]), k(rw[r]), k(rr[r]), k(ro[r]), usd(rcost[r]), (r in unk ? " + ?" : "")
  }
  printf "\n## By model, effort and agent\n\n| Command | Model | Effort | Agent | Calls | Input | Cache write | Cache read | Output | Cost |\n"
  printf "|---------|-------|--------|-------|-------|-------|-------------|------------|--------|------|\n"
  for (i = 1; i <= nm; i++) {
    split(ml[i], f, "\t")
    printf "| `%s` | %s | %s | %s | %d | %s | %s | %s | %s | %s |\n", rcmd[f[2]], f[3], f[4], f[5], f[6], k(f[7]), k(f[8] + f[9]), k(f[10]), k(f[11]), usd(f[12])
  }
  # Agent runs per command and agent (the subagent budget of the board), over the runs whose sessions counted
  # them: a subagent row without a number ("-", a session parsed by an older version) leaves its run out. No
  # counted run: no section, like a usage.md written before it.
  for (i = 1; i <= nm; i++) { split(ml[i], f, "\t"); if (f[5] != "main" && f[13] !~ /^[0-9]+$/) unc[f[2]] = 1 }
  cn = na = 0
  for (i = 1; i <= nr; i++) {
    r = rid[i]
    if (r in unc) continue
    cn++
    for (j = 1; j <= nm; j++) {
      split(ml[j], f, "\t")
      if (f[2] != r || f[5] == "main" || !(f[13] + 0)) continue
      a = rcmd[r] SUBSEP f[5]
      if (!(a in ar)) ao[++na] = a
      ar[a] += f[13]
    }
  }
  if (!cn) exit
  printf "\n## Agent runs\n\nSubagents launched per command, each counted once per run however often it was resumed.\n"
  if (cn < nr) printf "Lower bound: %d of %d runs were measured before agent runs were counted.\n", nr - cn, nr
  if (!na) { printf "\nNo run launched a subagent.\n"; exit }
  printf "\n| Command | Agent | Runs |\n|---------|-------|------|\n"
  for (i = 1; i <= na; i++) { split(ao[i], f, SUBSEP); printf "| `%s` | %s | %d |\n", f[1], f[2], ar[ao[i]] }
}
'

parse
if [ "$mode" = tsv ]; then
  resolve ""
  exit 0
fi
recs=$(resolve "$change")
nd=$(printf '%s' "$TRXS" | grep -c .)
printf '%s\n' "$recs" | grep -q '^R' || { echo "INFO  no run of $change in the transcripts ($nd transcript director$([ "$nd" = 1 ] && echo y || echo ies))" >&2; exit 3; }
# runs in start order
{ printf '%s\n' "$recs" | grep -v '^R'; printf '%s\n' "$recs" | grep '^R' | sort -t "$(printf '\t')" -k7,7n; } \
  | ONLY="$change" SHARED="$shared" awk "$MD_AWK"
