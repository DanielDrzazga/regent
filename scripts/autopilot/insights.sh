#!/usr/bin/env bash
# insights.sh — sourced by scripts/autopilot.sh: `autopilot.sh insights [--since YYYY-MM-DD]`, the trends behind the
# morning report (docs/autopilot.md#insights). Read-only: no tracker call, no session, nothing written but a temporary
# directory. This host's data of this project: the ledger, ticks.log and the step reports and streams of the worktrees
# (wt/<change>/.autopilot, done/<change>-<epoch>).
#
#   insights_cmd [--since YYYY-MM-DD]   the period from that day (default: the last 7 days) up to now next to the period
#                                       of the same length before it, in markdown on stdout; no data → one sentence
#
# How the numbers are made:
#   delivered        an issue whose first `MR <key> ready` line lies in the period (a redelivery after a rework is none)
#   cost per issue   the ledger lines of these issues up to that delivery
#   first verify     per issue the first verify tick that gave a verdict, by the step after it: apply → failed, anything
#                    else → passed, needs-human → failed, no step yet → open
#   verify round     the n-th verify session of the issue
#   stop             a tick that ended needs-human; its reason from the step's report (attention.sh attn_cat; a split
#                    proposal; no report: rework for a rework step, else unknown); the wait lasts until the next PICK
#   denied calls     the permission_denied events of the streams, grouped by program (git, npm, npx, make: with the
#                    subcommand); plain reads as denials.sh tells them

INSIGHTS_DAYS=7

# _in_epoch <ISO local time>: the epoch
_in_epoch() {
  local t=${1/T/ }
  ap_date 0 '%s' >/dev/null
  if [ "$AP_DATE_GNU" = 1 ]; then date -d "$t" +%s 2>/dev/null
  else date -j -f '%Y-%m-%d %H:%M:%S' "$t" +%s 2>/dev/null; fi
}

# _in_dirs <key>: the .autopilot directories of the issue on this host, the live one and the finished ones
_in_dirs() {
  local d
  for d in "$(project_dir)/wt/$1"-*/.autopilot "$(project_dir)/done/$1"-*; do [ -d "$d" ] && printf '%s\n' "$d"; done
}

# _in_reason <key> <step> <ISO time of the tick>: why the tick parked the issue
_in_reason() {
  local t d f e best=0 file=""
  t=$(_in_epoch "$3"); [ -n "$t" ] || { echo unknown; return 0; }
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    for f in "$d/$2"-*.report.md; do
      e=${f##*-}; e=${e%.report.md}
      case "$e" in ''|*[!0-9]*) continue ;; esac
      # the report is written inside the tick: at most an hour before its last line
      if [ "$e" -le "$((t + 5))" ] && [ "$e" -ge "$((t - 3600))" ] && [ "$e" -gt "$best" ]; then best=$e; file=$f; fi
    done
  done <<EOF
$(_in_dirs "$1")
EOF
  if [ -z "$file" ]; then if [ "$2" = rework ]; then echo rework; else echo unknown; fi
  elif grep -q '^#* *SPLIT PROPOSAL' "$file"; then echo split
  else attn_cat "$file"; fi
}

# _in_denials <from> <to>: "<read|other> TAB <program>" per denied call of the streams that ended in [from, to)
_in_denials() {
  local f e
  for f in "$(project_dir)"/wt/*/.autopilot/*-[0-9]*.jsonl "$(project_dir)"/done/*/*-[0-9]*.jsonl; do
    e=${f##*-}; e=${e%.jsonl}
    case "$e" in ''|*[!0-9]*) continue ;; esac
    [ "$e" -ge "$1" ] && [ "$e" -lt "$2" ] || continue
    grep -q '"permission_denied"' "$f" || continue
    jq -R -r -s '[split("\n")[] | fromjson? | select(type == "object")] as $all
      | ([$all[] | select(.type == "assistant") | .message.content[]? | select(.type == "tool_use") | {key: .id, value: .input}] | from_entries) as $in
      | $all[] | select(.type == "system" and .subtype == "permission_denied")
      | {tool_name, tool_input: ($in[.tool_use_id // ""] // {})} | tojson' "$f" 2>/dev/null
  done | jq -s -r '.[] | (.tool_name // "?") + "\t" + ((if .tool_name == "Bash" then .tool_input.command
        else ([.tool_input | .file_path?, .path?, .glob?] | map(strings) | join(" /")) end // "") | gsub("\r"; "") | gsub("\n"; "\u0001"))' \
    | LC_ALL=C awk -F '\t' "$DENIALS_AWK"'
        # the program the call was about: the first command after cd, assignments and the shell keywords
        function program(s,   n, w, i, p) {
          gsub(/\001/, " ; ", s); gsub(/[;&|()]+/, " ; ", s); n = split(s, w, /[ \t]+/)
          for (i = 1; i <= n; i++) {
            if (w[i] == "" || w[i] == ";" || w[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || word_at(w[i], "do then else if while until ! { env time")) continue
            if (word_at(w[i], "cd for echo mkdir")) { p = w[i]; while (i <= n && w[i] != ";") i++; if (i < n) continue; return p }
            if (w[i] == "timeout") { i++; continue }
            break
          }
          if (i > n) return p == "" ? "?" : p
          p = w[i]; sub(/^.*\//, "", p); gsub(/[^A-Za-z0-9_.+-]/, "", p)
          if (word_at(p, "git npm npx make yarn pnpm")) for (i++; i <= n && w[i] != ";"; i++) if (w[i] !~ /^-/ && w[i] ~ /^[A-Za-z0-9:_-]+$/) return p " " w[i]
          return p == "" ? "?" : p
        }
        { a = substr($0, length($1) + 2)
          plainread = ($1 == "Bash") ? reads(a) : (word_at($1, "Read Grep Glob LS NotebookRead") && !secret(a))
          print (plainread ? "read" : "other") "\t" ($1 == "Bash" ? program(a) : $1) }'
}

insights_cmd() {
  local since="" now from before proj tmp day
  while [ $# -gt 0 ]; do
    case "$1" in
      --since) [ $# -ge 2 ] || usage; since=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  now=$(ap_now); proj=$(basename "$(pwd)")
  if [ -n "$since" ]; then
    case "$since" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) echo "ERROR --since $since: a date YYYY-MM-DD"; return 2 ;; esac
    from=$(_in_epoch "${since}T00:00:00")
    [ -n "$from" ] && [ "$(ap_date "$from" '%Y-%m-%d')" = "$since" ] || { echo "ERROR --since $since: no such day"; return 2; }
    [ "$from" -lt "$now" ] || { echo "ERROR --since $since: not in the past"; return 2; }
  else from=$((now - INSIGHTS_DAYS * 86400)); fi
  before=$((from - (now - from)))
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/regent-insights.XXXXXX") || return 2
  { [ ! -f "$LEDGER_FILE" ] || _ledger_read; } | LC_ALL=C awk -F '\t' -v p="$proj" '$2 == p && $1 ~ /^[0-9]+$/' | sort -n -k1,1 > "$tmp/ledger"
  { [ ! -f "$AP_HOME/ticks.log" ] || LC_ALL=C awk -v p="$proj" '$2 == p && ($3 == "TICK" || $3 == "PICK" || $3 == "MR")' "$AP_HOME/ticks.log"; } > "$tmp/ticks"
  if ! awk -F '\t' '$4 != "pruned" && $4 != "probe" { f = 1; exit } END { exit !f }' "$tmp/ledger"; then
    echo "No autopilot session of $proj on this host yet."
    rm -rf "$tmp"; return 0
  fi
  # the stops with their reason: "<iso> <key> <reason>"
  LC_ALL=C awk '$3 == "TICK" { k = s = o = ""; for (i = 5; i <= NF; i++) { if (sub(/^picked=/, "", $i)) k = $i; else if (sub(/^step=/, "", $i)) s = $i; else if (sub(/^outcome=/, "", $i)) o = $i }
                  if (o == "needs-human") print $1, k, s }' "$tmp/ticks" \
    | while read -r day key step; do
        if [ "$day" \< "$(ap_date "$before" '%Y-%m-%dT%H:%M:%S')" ]; then continue; fi
        printf '%s %s %s\n' "$day" "$key" "$(_in_reason "$key" "$step" "$day")"
      done > "$tmp/stops"
  { _in_denials "$from" "$((now + 1))" | sed 's/^/1	/'; _in_denials "$before" "$from" | sed 's/^/0	/'; } > "$tmp/denials"

  LC_ALL=C awk -v proj="$proj" -v B="$before" -v F="$from" -v N="$now" \
      -v Biso="$(ap_date "$before" '%Y-%m-%dT%H:%M:%S')" -v Fiso="$(ap_date "$from" '%Y-%m-%dT%H:%M:%S')" -v Niso="$(ap_date "$now" '%Y-%m-%dT%H:%M:%S')" '
    # seconds of a local ISO time on a calendar without time zones: differences only (off by an hour over a clock change)
    function secs(iso,   y, m, d, a) {
      y = substr(iso, 1, 4) + 0; m = substr(iso, 6, 2) + 0; d = substr(iso, 9, 2) + 0
      if (m <= 2) { y--; m += 12 }
      a = 365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * (m - 3) + 2) / 5) + d
      return a * 86400 + substr(iso, 12, 2) * 3600 + substr(iso, 15, 2) * 60 + substr(iso, 18, 2)
    }
    function per(iso) { return iso >= Fiso ? 1 : (iso >= Biso ? 0 : -1) }
    function eper(e) { return e >= F ? 1 : (e >= B ? 0 : -1) }
    function money(x) { return sprintf("$%.2f", x) }
    function pct(a, b) { return b > 0 ? sprintf("%d %%", a * 100 / b + 0.5) : "—" }
    function dur(s,   h) {
      if (s < 0) s = 0
      if (s < 3600) return int(s / 60 + 0.5) " min"
      h = int(s / 3600 + 0.5); return h < 48 ? h " h" : int(h / 24) " d" (h % 24 ? " " h % 24 " h" : "")
    }
    # the median of list[1..n] (sorted in place)
    function median(list, n,   i, j, t) {
      for (i = 2; i <= n; i++) { t = list[i]; for (j = i - 1; j >= 1 && list[j] > t; j--) list[j + 1] = list[j]; list[j + 1] = t }
      return n % 2 ? list[(n + 1) / 2] : (list[n / 2] + list[n / 2 + 1]) / 2
    }
    function cell(p, s) { return (p == 0 && nodata) ? "—" : s }
    function med(arr, p, n,   v, i) { if (!n) return "—"; split("", v); for (i = 1; i <= n; i++) v[i] = arr[p, i]; return dur(median(v, n)) }
    BEGIN { off = secs(Niso) - N }
    FILENAME ~ /\/ledger$/ {
      split($0, l, "\t")
      if (l[4] == "pruned") { pruned = 1; next }
      if (firstl == "") firstl = l[1]
      n = ++nl; le[n] = l[1]; lk[n] = l[3]; ls[n] = l[4]; lc[n] = l[5]
      if (l[4] != "probe" && l[4] != "triage" && !(l[3] in start)) start[l[3]] = l[1] + off
      next
    }
    FILENAME ~ /\/ticks$/ {
      if (firstt == "") firstt = $1
      if ($3 == "MR") { if ($5 == "ready" && !($4 in deliv)) { deliv[$4] = $1; dord[++nd] = $4 } next }
      if ($3 == "PICK") {
        if ($4 in wait) { np[$4, wait[$4]] = $1; delete wait[$4] }
        next
      }
      k = s = o = ""
      for (i = 5; i <= NF; i++) { if (sub(/^picked=/, "", $i)) k = $i; else if (sub(/^step=/, "", $i)) s = $i; else if (sub(/^outcome=/, "", $i)) o = $i }
      if (k == "" || k == "-") next
      if (o == "needs-human") wait[k] = $1
      # the first verdict of the issue: by the outcome, else by the step after it
      if ((k in vopen) && s != "verify") { vres[k] = (s == "apply") ? 0 : 1; delete vopen[k] }
      else if (s == "verify" && !(k in vday) && (o == "advanced" || o == "needs-human")) {
        vday[k] = $1; vord[++nv] = k
        if (o == "needs-human") vres[k] = 0; else vopen[k] = 1
      }
      next
    }
    FILENAME ~ /\/stops$/ {
      p = per($1); if (p < 0) next
      stops[p]++; r[p, $3]++; if (!($3 in rs)) { rs[$3] = 1; rord[++nr] = $3 }
      if (($2, $1) in np) { w = secs(np[$2, $1]) - secs($1); aw[p, ++naw[p]] = w; rw[p SUBSEP $3, ++nrw[p, $3]] = w } else still[p]++
      next
    }
    { split($0, x, "\t"); den[x[1]]++; if (x[2] == "read") dread[x[1]]++
      if (!(x[3] in ds)) { ds[x[3]] = 1; dn[++ndn] = x[3] } dc[x[1], x[3]]++ }
    END {
      nodata = (firstl == "" || firstl >= F) && (firstt == "" || firstt >= Fiso)
      for (i = 1; i <= nl; i++) {
        if (ls[i] == "verify") round[i] = ++vn[lk[i]]
        p = eper(le[i]); if (p < 0) continue
        spend[p] += lc[i]; sc[p, ls[i]] += lc[i]; sn[p, ls[i]]++
        if (!(ls[i] in st)) { st[ls[i]] = 1; sord[++ns] = ls[i] }
        if (ls[i] == "verify") { q = round[i] > 3 ? 4 : round[i]; vc[p, q] += lc[i]; vs[p, q]++; if (q > maxr) maxr = q }
      }
      for (i = 1; i <= nd; i++) {
        k = dord[i]; p = per(deliv[k]); if (p < 0) continue
        dcount[p]++; t = secs(deliv[k])
        for (j = 1; j <= nl; j++) if (lk[j] == k && le[j] + off <= t + 5) dcost[p] += lc[j]
        if (k in start) dt[p, ++ndt[p]] = t - start[k]
      }
      for (i = 1; i <= nv; i++) { k = vord[i]; p = per(vday[k]); if (p < 0) continue; if (k in vres) { vt[p]++; vp[p] += vres[k] } else vo[p]++ }

      printf "# Regent autopilot insights — %s\n\n", proj
      printf "%s → %s, next to the same length of time before it (from %s). This host only.\n\n", substr(Fiso, 1, 10), substr(Niso, 1, 10), substr(Biso, 1, 10)
      printf "Data: "
      if (firstl != "") printf "sessions since %s", DAY_L
      if (firstt != "") printf "%sticks since %s", (firstl != "" ? ", " : ""), substr(firstt, 1, 10)
      printf "."
      if (pruned) printf " Older sessions are pruned from the ledger (one sum per issue is left, not counted here)."
      if (nodata) printf " Nothing before this period."
      else if ((firstl == "" || firstl > B) || (firstt == "" || firstt > Biso)) printf " The period before is **not covered whole**: its numbers are too low."
      printf "\n\n| | this period | before |\n| --- | --- | --- |\n"
      printf "| Issues delivered | %d | %s |\n", dcount[1], cell(0, dcount[0] + 0)
      printf "| Cost per delivered issue | %s | %s |\n", dcount[1] ? money(dcost[1] / dcount[1]) : "—", cell(0, dcount[0] ? money(dcost[0] / dcount[0]) : "—")
      printf "| First session → delivery, median | %s | %s |\n", med(dt, 1, ndt[1]), cell(0, med(dt, 0, ndt[0]))
      for (p = 0; p <= 1; p++) v1[p] = (vt[p] ? (vp[p] + 0) " of " vt[p] " (" pct(vp[p], vt[p]) ")" : "—") (vo[p] ? " · " vo[p] " open" : "")
      printf "| First verify passed | %s | %s |\n", v1[1], cell(0, v1[0])
      printf "| Spend | %s | %s |\n", money(spend[1]), cell(0, money(spend[0]))
      printf "| Stops for a person | %d | %s |\n", stops[1], cell(0, stops[0] + 0)
      printf "| Waiting for a person, median | %s%s | %s |\n", med(aw, 1, naw[1]), (still[1] ? " · " still[1] " waiting" : ""), cell(0, med(aw, 0, naw[0]) (still[0] ? " · " still[0] " waiting" : ""))

      printf "\n## Cost by step\n\n| Step | sessions | cost | share | cost before | share before |\n| --- | --- | --- | --- | --- | --- |\n"
      while (1) {
        best = ""; for (i = 1; i <= ns; i++) if (!(sord[i] in shown) && (best == "" || sc[1, sord[i]] + 0 > sc[1, best] + 0)) best = sord[i]
        if (best == "") break
        shown[best] = 1
        printf "| `%s` | %d | %s | %s | %s | %s |\n", best, sn[1, best], money(sc[1, best]), pct(sc[1, best], spend[1]), cell(0, money(sc[0, best])), cell(0, pct(sc[0, best], spend[0]))
      }
      if (maxr) {
        printf "\n## Verify by round\n\n| Round | sessions | cost | sessions before | cost before |\n| --- | --- | --- | --- | --- |\n"
        for (q = 1; q <= maxr; q++) printf "| %s | %d | %s | %s | %s |\n", (q == 4 ? "4 and later" : q), vs[1, q], money(vc[1, q]), cell(0, vs[0, q] + 0), cell(0, money(vc[0, q]))
      }
      if (nr) {
        printf "\n## Stops for a person\n\n| Reason | stops | median wait | stops before | median wait before |\n| --- | --- | --- | --- | --- |\n"
        m = split("question tools rule rework split unknown", order, " ")
        for (i = 1; i <= m; i++) if (order[i] in rs) { a = order[i]
          printf "| %s | %d | %s | %s | %s |\n", a, r[1, a], med(rw, 1 SUBSEP a, nrw[1, a]), cell(0, r[0, a] + 0), cell(0, med(rw, 0 SUBSEP a, nrw[0, a])) }
        printf "\nThe wait runs from the stop to the next step of the issue: nights, weekends and hours outside the window count.\n"
      }
      if (den[1] + den[0]) {
        printf "\n## Denied calls\n\n%d in this period, %d of them plain reads%s.\n\n| Command | denied | before |\n| --- | --- | --- |\n", den[1], dread[1], (nodata ? "" : "; " (den[0] + 0) " before, " (dread[0] + 0) " plain reads")
        for (c = 1; c <= 8; c++) {
          best = ""; for (i = 1; i <= ndn; i++) if (!(dn[i] in dshown) && (best == "" || dc[1, dn[i]] + 0 > dc[1, best] + 0)) best = dn[i]
          if (best == "" || !dc[1, best]) break
          dshown[best] = 1
          printf "| `%s` | %d | %s |\n", best, dc[1, best], cell(0, dc[0, best] + 0)
        }
      }
    }' DAY_L="$(ap_date "$(awk -F '\t' '$4 != "pruned" { print $1; exit }' "$tmp/ledger")" '%Y-%m-%d')" "$tmp/ledger" "$tmp/ticks" "$tmp/stops" "$tmp/denials"
  rm -rf "$tmp"
}
