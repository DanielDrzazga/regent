#!/usr/bin/env bash
# Statusline: context counter with a warning threshold.
# Input: JSON on stdin (Claude Code passes context_window.* precomputed). Requires jq — without it the
# line says so and the script exits 0 (a status line must not fail).

# printf %.2f needs a dot decimal separator — a locale such as pl_PL would print "0,00" and fail.
export LC_NUMERIC=C
# the token cache is the user's own: no group/other access on a shared host
umask 077

command -v jq >/dev/null 2>&1 || { echo "Regent statusline: jq not found — install jq (brew install jq / apt install jq)"; exit 0; }

input=$(cat)

# Rate-limit snapshot for autopilot (docs/autopilot.md#limits): the windows of .rate_limits, with the write time,
# to ~/.cache/regent/limits.json (REGENT_LIMITS_FILE overrides). No rate_limits → the file stays as it is.
# One jq call, temp file + mv; any failure is silent and leaves the line and the exit code alone.
LIMITS_FILE=${REGENT_LIMITS_FILE:-${HOME:-/tmp}/.cache/regent/limits.json}
SNAP=$(printf '%s' "$input" | jq -c --argjson w "$(date +%s)" '
  .rate_limits | objects
  | {written: $w} + (with_entries(select((.key == "five_hour" or .key == "seven_day") and (.value | type) == "object"))
                     | map_values({used_percentage, resets_at}))' 2>/dev/null)
case "$SNAP" in
  *five_hour*|*seven_day*)
    mkdir -p "$(dirname "$LIMITS_FILE")" 2>/dev/null \
      && printf '%s\n' "$SNAP" > "$LIMITS_FILE.tmp.$$" 2>/dev/null \
      && mv "$LIMITS_FILE.tmp.$$" "$LIMITS_FILE" 2>/dev/null
    rm -f "$LIMITS_FILE.tmp.$$" 2>/dev/null ;;
esac

MODEL=$(echo "$input" | jq -r '.model.display_name // "?"')
USED_PCT=$(echo "$input" | jq -r '.context_window.used_percentage // 0' | cut -d. -f1)
IN=$(echo "$input"  | jq -r '.context_window.total_input_tokens  // 0')
OUT=$(echo "$input" | jq -r '.context_window.total_output_tokens // 0')
MAX=$(echo "$input" | jq -r '.context_window.context_window_size // 0')
COST=$(echo "$input" | jq -r '.cost.total_cost_usd // 0')

# effort: statusline JSON (when CC provides it) → env CLAUDE_EFFORT → settings.json modelSettings[id].effortLevel
EFFORT=$(echo "$input" | jq -r '(.effort.level // .effort // .model.effort) | strings' 2>/dev/null)
[ -z "$EFFORT" ] && EFFORT="$CLAUDE_EFFORT"
if [ -z "$EFFORT" ]; then
  MODEL_ID=$(echo "$input" | jq -r '.model.id // empty' | sed 's/\[.*\]$//')
  EFFORT=$(jq -r --arg id "$MODEL_ID" '.modelSettings[$id].effortLevel // .effortLevel // empty' \
    "$HOME/.claude/settings.json" 2>/dev/null)
fi
[ -n "$EFFORT" ] && MODEL="$MODEL · $EFFORT"

TOTAL=$((IN + OUT))

# Cumulative session total from the transcript (main session + subagents), dedup by message.id.
# NEW = input + cache write + output (truly new tokens), ALL = including cache read.
# Per-prompt details: ${CLAUDE_PLUGIN_ROOT}/scripts/session-tokens.sh
TRANSCRIPT=$(echo "$input" | jq -r '.transcript_path // empty')
NEW=0; ALL=0
if [ -n "$TRANSCRIPT" ] && [ -f "$TRANSCRIPT" ]; then
  files=("$TRANSCRIPT")
  for s in "${TRANSCRIPT%.jsonl}"/subagents/*.jsonl; do [ -f "$s" ] && files+=("$s"); done
  # cache: recount only when some file grew (wc -c — stat -f/-c differs between BSD and GNU)
  key=$(for f in "${files[@]}"; do wc -c < "$f"; done | tr -d ' ' | tr '\n' ' ')
  # in the plugin's cache directory (as the board and price list), not a predictable name in a shared /tmp
  cdir="${HOME:-/tmp}/.cache/regent/statusline"
  cache="$cdir/$(basename "$TRANSCRIPT" .jsonl)"
  if [ -f "$cache" ] && [ "$(head -1 "$cache")" = "$key" ]; then
    read -r NEW ALL < <(sed -n 2p "$cache")
  else
    read -r NEW ALL < <(grep -h '"usage"' "${files[@]}" \
      | jq -r 'select(.type == "assistant" and .message.usage != null) | .message
               | "\(.id) \((.usage.input_tokens // 0) + (.usage.cache_creation_input_tokens // 0) + (.usage.output_tokens // 0)) \(.usage.cache_read_input_tokens // 0)"' 2>/dev/null \
      | awk '!seen[$1]++ { n += $2; c += $3 } END { printf "%d %d\n", n, n + c }')
    # once per session (its first count): drop the caches of sessions idle for over a week
    [ -f "$cache" ] || { mkdir -p "$cdir" 2>/dev/null; find "$cdir" -type f -mtime +7 -exec rm -f {} + 2>/dev/null; }
    printf '%s\n%s %s\n' "$key" "${NEW:-0}" "${ALL:-0}" > "$cache" 2>/dev/null
  fi
fi

# tokens in short form (k)
fmt() { local n=${1:-0}
  if   [ "$n" -ge 1000000 ]; then printf '%d.%dM' $((n/1000000)) $((n%1000000/100000))
  elif [ "$n" -ge 1000 ];    then echo "$((n/1000))k"
  else echo "$n"; fi; }
TOTAL_H=$(fmt "$TOTAL")
MAX_H=$(fmt "$MAX")

# color + label by the tokens CURRENTLY in the window (total_* come from the most recent API response,
# not session sums). Thresholds: the lower of an absolute value and a share of the window — the absolute
# one warns on cost in a 1M window (where 80% is far too late), the share keeps them reachable in a
# 200k window. watch = min(150k, 50%), time to /clear = min(250k, 75%); unknown window → absolute only.
WARN=150000; CLEAR=250000
if [ "$MAX" -gt 0 ] 2>/dev/null; then
  [ $((MAX / 2)) -lt "$WARN" ] && WARN=$((MAX / 2))
  [ $((MAX * 3 / 4)) -lt "$CLEAR" ] && CLEAR=$((MAX * 3 / 4))
fi
if   [ "$TOTAL" -ge "$CLEAR" ]; then C="\033[31m"; TAG="⛔ time to /clear"
elif [ "$TOTAL" -ge "$WARN" ];  then C="\033[33m"; TAG="⚠ watch"
else                               C="\033[32m"; TAG=""
fi
R="\033[0m"; DIM="\033[2m"

printf "${DIM}%s${R} ${C}ctx %s%% (%s/%s)${R} ${C}%s${R} ${DIM}tokens %s (with cache %s)${R} ${DIM}\$%.2f${R}" \
  "$MODEL" "$USED_PCT" "$TOTAL_H" "$MAX_H" "$TAG" "$(fmt "$NEW")" "$(fmt "$ALL")" "$COST"
