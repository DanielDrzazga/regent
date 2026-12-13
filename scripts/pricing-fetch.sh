#!/usr/bin/env bash
# pricing-fetch.sh — keeps a fresh copy of the Claude API price list for scripts/usage.sh, with no user action.
#
# Downloads the markdown of Anthropic's pricing page, reads its "Model pricing" table and writes
# ~/.cache/regent/pricing.tsv in the format of scripts/pricing.tsv (the copy shipped with the plugin, used
# whenever no valid fetched list exists). The page's prices win; a model the page no longer lists keeps the
# shipped list's price, so it never turns into an unknown cost. usage.sh takes the newer list by its as-of date.
# At most one attempt per day; the plugin's SessionStart hook runs it in the background, so a session never waits.
# Offline, behind a blocked proxy, or when the page changed its layout: nothing is written and the last good
# list stays — a table that does not parse exactly is rejected whole, never partly applied.
#
# Usage:  pricing-fetch.sh [--force]     --force: ignore the once-a-day limit
# Environment:
#   REGENT_PRICING_FETCH=0   never fetch (no network from the plugin); the shipped list is used
#                            (else the pricing_fetch plugin option — scripts/lib/regent-options.sh)
#   REGENT_PRICING_URL       the source (default: the pricing page's markdown; a file:// URL in tests)
#   REGENT_PRICING_CACHE     the fetched list (default: ~/.cache/regent/pricing.tsv)
#   HTTPS_PROXY / NO_PROXY   honoured by curl, as everywhere
# Exit code: always 0 — a failed fetch is not an error for the caller. Writes nothing to stdout.

set -u
# files under ~/.cache/regent are the user's own (as the board and usage cache)
umask 077
# Numbers with a dot decimal separator whatever the user's locale — pl_PL would print "0,04" and break
# the price parsing. LC_ALL overrides LC_NUMERIC, so it is split up first (the character set stays).
if [ -n "${LC_ALL:-}" ]; then export LC_CTYPE="$LC_ALL"; unset LC_ALL; fi
export LC_NUMERIC=C
URL=${REGENT_PRICING_URL:-https://platform.claude.com/docs/en/about-claude/pricing.md}
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/regent-options.sh"
SHIPPED="$HERE/pricing.tsv"
OUT=${REGENT_PRICING_CACHE:-${HOME:-/tmp}/.cache/regent/pricing.tsv}
force=0
[ "${1:-}" = --force ] && force=1

fetch=$(opt_value REGENT_PRICING_FETCH pricing_fetch)
[ "${fetch:-1}" = 0 ] && exit 0
command -v curl >/dev/null 2>&1 || exit 0
dir=$(dirname "$OUT")
mkdir -p "$dir" 2>/dev/null || exit 0
stamp="$OUT.checked"
# once a day, successful or not: a dead network must not mean a request per session
[ $force = 0 ] && [ -f "$stamp" ] && [ -z "$(find "$stamp" -mmin +1440 2>/dev/null)" ] && exit 0
lock="$OUT.lock"
[ -d "$lock" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ] && rmdir "$lock" 2>/dev/null
mkdir "$lock" 2>/dev/null || exit 0
trap 'rmdir "$lock" 2>/dev/null; rm -f "$OUT.page.$$" "$OUT.new.$$"' EXIT
touch "$stamp"

curl -fsSL --connect-timeout 5 --max-time 10 -o "$OUT.page.$$" "$URL" 2>/dev/null || exit 0

# The "## Model pricing" table: | Model | Base input | 5m cache writes | 1h cache writes | Cache hits | Output |.
# The header must read exactly so, or the columns may have moved. A model name becomes its API id
# ("Claude Opus 5.5" → claude-opus-5-5); a note in parentheses is dropped, and of a model priced by prompt
# length only the base tier is kept ("for prompts up to …"), as in the shipped list. Footnote marks are dropped.
today=$(date -u +%Y-%m-%d)
awk -v today="$today" -v url="$URL" -v shipped="$SHIPPED" '
function num(s) { gsub(/<sup>[^<]*<\/sup>/, "", s); if (match(s, /\$[0-9]+(\.[0-9]+)?/)) return substr(s, RSTART + 1, RLENGTH - 1); return "" }
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
/^## / { on = ($0 ~ /^## Model pricing[ \t]*$/); next }
!on || !/^\|/ { next }
{
  n = split($0, c, "|"); for (i = 1; i <= n; i++) c[i] = trim(c[i])
  if (!head) {
    head = 1
    if (c[2] != "Model" || c[3] !~ /^Base input/ || c[4] !~ /^5m cache write/ || c[5] !~ /^1h cache write/ || c[6] !~ /^Cache hits/ || c[7] !~ /^Output/) { bad = "header"; exit }
    next
  }
  if (c[2] ~ /^:?-+/) next
  name = c[2]
  if (name ~ /\(for prompts over/) next
  sub(/[ \t]*\(.*$/, "", name)
  if (name !~ /^Claude [A-Za-z]+ [0-9]+(\.[0-9]+)*$/) { bad = "name " name; exit }
  id = tolower(name); gsub(/[ .]/, "-", id)
  in_ = num(c[3]); w5 = num(c[4]); w1 = num(c[5]); cr = num(c[6]); out = num(c[7])
  if (in_ == "" || w5 == "" || w1 == "" || cr == "" || out == "" || in_ + 0 <= 0 || out + 0 <= 0) { bad = "price " name; exit }
  if (id in seen) next
  seen[id] = 1; rows++
  line[rows] = id "\t" in_ "\t" out "\t" w5 "\t" w1 "\t" cr
}
END {
  if (bad != "" || rows < 5) exit 1
  # models the page does not list (any more) keep the shipped price
  while ((getline l < shipped) > 0) {
    if (l ~ /^#/ || l !~ /\t/) continue
    split(l, f, "\t"); if (!(f[1] in seen)) { seen[f[1]] = 1; line[++rows] = l; kept++ }
  }
  print "# Claude API prices in USD per million tokens, fetched by scripts/pricing-fetch.sh from"
  print "# " url
  print "# Do not edit: the next fetch replaces it. Delete it to fall back to the list shipped with the plugin."
  if (kept) printf "# %d model(s) not on the page keep the price of the shipped scripts/pricing.tsv\n", kept
  printf "# as-of\t%s\n", today
  print "# model\tinput\toutput\tcache_write_5m\tcache_write_1h\tcache_read"
  for (i = 1; i <= rows; i++) print line[i]
}' "$OUT.page.$$" > "$OUT.new.$$" || exit 0

mv -f "$OUT.new.$$" "$OUT"
exit 0
