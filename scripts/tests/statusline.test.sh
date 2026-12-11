#!/usr/bin/env bash
# Tests for scripts/statusline.sh — line with the model and transcript tokens (dedup by message.id,
# subagents), cache refreshed when the transcript grows.
# Usage: bash scripts/tests/statusline.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
SL="$(cd "$(dirname "$0")" && pwd)/../statusline.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/statusline.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/tr/s1/subagents" "$T/nobin"
pass=0
fail=0

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/    /'; }

# runs without jq (PATH with no tools at all): one clear line, exit code 0
name="no jq on PATH — one line, exit 0"
out=$(printf '{}' | PATH="$T/nobin" "$BASH" "$SL" 2>&1); code=$?
if [ "$code" -eq 0 ]; then ok; else ko "exit code $code, expected 0"; fi
if [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] && printf '%s' "$out" | grep -qF 'jq not found'; then ok; else ko "expected one line with 'jq not found'"; fi

command -v jq >/dev/null 2>&1 || { echo "statusline tests: $pass passed, $fail failed (SKIP the rest: no jq — statusline requires it)"; [ "$fail" -eq 0 ]; exit; }
msg() { printf '{"type":"assistant","message":{"id":"%s","usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"output_tokens":%s,"cache_read_input_tokens":%s}}}\n' "$@"; }
# run [input_tokens output_tokens window_size used_percentage] — defaults are the fixture in docs/statusline.md
run() {
  json=$(printf '{"model":{"display_name":"Opus"},"context_window":{"used_percentage":%s,"total_input_tokens":%s,"total_output_tokens":%s,"context_window_size":%s},"cost":{"total_cost_usd":0.5},"transcript_path":"%s"}' \
    "${4:-12.5}" "${1:-1000}" "${2:-500}" "${3:-200000}" "$T/tr/s1.jsonl")
  out=$(printf '%s' "$json" | CLAUDE_EFFORT= TMPDIR="$T" HOME="$T" "$BASH" "$SL" 2>&1 | sed "s/$(printf '\033')\[[0-9;]*m//g")
}
expect_not() { if printf '%s' "$out" | grep -qF -- "$1"; then ko "unexpected: $1"; else ok; fi; }
expect_has() { if printf '%s' "$out" | grep -qF -- "$1"; then ok; else ko "missing: $1"; fi; }

# a: 10+20+5 new, 100 from cache; duplicate a skipped; b: 2000 new, 5000 from cache
{ msg a 10 20 5 100; msg a 10 20 5 100; msg b 2000 0 0 5000; } > "$T/tr/s1.jsonl"

name="model, context and cost from the JSON"
run; expect_has 'Opus'; expect_has 'ctx 12% (1k/200k)'; expect_has '$0.50'

name="transcript tokens deduped by message.id"
expect_has 'tokens 2k (with cache 7k)'

name="doc example line is what the script prints for the fixture"
expect_has 'Opus ctx 12% (1k/200k)  tokens 2k (with cache 7k) $0.50'

# thresholds: current window contents vs min(150k / 250k, 50% / 75% of the window)
name="200k window: 100k-149k is watch (the 150k absolute threshold alone would be too late)"
run 110000 1000 200000 55; expect_has '⚠ watch'; expect_not 'time to /clear'
name="200k window: 150k and above is time to /clear (250k is never reached there)"
run 155000 1000 200000 77; expect_has '⛔ time to /clear'
name="200k window: below half is calm"
run 90000 1000 200000 45; expect_not 'watch'; expect_not 'time to /clear'
name="1M window: absolute thresholds apply — 120k calm, 160k watch, 260k clear"
run 120000 0 1000000 12; expect_not 'watch'; expect_not 'time to /clear'
run 160000 0 1000000 16; expect_has '⚠ watch'
run 260000 0 1000000 26; expect_has '⛔ time to /clear'
name="unknown window size (0): absolute thresholds only"
run 160000 0 0 0; expect_has '⚠ watch'; expect_not 'time to /clear'

name="subagent and transcript growth refresh the cache"
msg c 3000 0 0 0 > "$T/tr/s1/subagents/x.jsonl"; msg d 1000 0 0 0 >> "$T/tr/s1.jsonl"
run; expect_has 'tokens 6k (with cache 11k)'

# owner-only (no group/other bits); NTFS under Git Bash has no such modes — skipped there
private() {
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ok; return ;; esac
  for f in "$@"; do
    m=$(ls -ld "$f" 2>/dev/null | cut -c5-10)
    [ "$m" = ------ ] || { ko "readable by others: $(ls -ld "$f" 2>&1)"; return; }
  done
  ok
}
SC="$T/.cache/regent/statusline"

name="cache in the plugin cache directory, private to the user, not a predictable TMPDIR file"
if [ -f "$SC/s1" ]; then ok; else ko "no cache at $SC/s1"; fi
if ls "$T"/claude-statusline-* >/dev/null 2>&1; then ko "cache file left in TMPDIR"; else ok; fi
private "$SC" "$SC/s1"

name="a session's first count removes the caches of sessions idle for over a week"
printf 'k\n1 1\n' > "$SC/old-session"; touch -t 200001010000 "$SC/old-session"
rm -f "$SC/s1"; msg e 1000 0 0 0 >> "$T/tr/s1.jsonl"
run; expect_has 'tokens 7k (with cache 12k)'
if [ -e "$SC/old-session" ]; then ko "old session cache kept"; else ok; fi
if [ -f "$SC/s1" ]; then ok; else ko "current session cache removed"; fi

# --- rate-limit snapshot for autopilot (~/.cache/regent/limits.json) ---------------------------------------
LF="$T/.cache/regent/limits.json"
# snap <rate_limits JSON or empty>: the line for the fixture plus .rate_limits when given
snap() {
  local rl=""
  [ -n "$1" ] && rl=",\"rate_limits\":$1"
  json=$(printf '{"model":{"display_name":"Opus"},"context_window":{"used_percentage":12.5,"total_input_tokens":1000,"total_output_tokens":500,"context_window_size":200000},"cost":{"total_cost_usd":0.5},"transcript_path":"%s"%s}' \
    "$T/tr/s1.jsonl" "$rl")
  printf '%s' "$json" | CLAUDE_EFFORT= TMPDIR="$T" HOME="$T" "$BASH" "$SL" > "$T/sl.out" 2>&1; code=$?
  out=$(sed "s/$(printf '\033')\[[0-9;]*m//g" "$T/sl.out")
}

name="no rate_limits in the input → no snapshot file"
rm -f "$LF"; snap ""
if [ -e "$LF" ]; then ko "limits.json written without rate_limits"; else ok; fi
base_line=$out

name="rate_limits → limits.json with both windows and the write time; the line and exit code unchanged"
before=$(date +%s)
snap '{"five_hour":{"used_percentage":42.5,"resets_at":1794918600},"seven_day":{"used_percentage":7,"resets_at":1794996000}}'
if [ "$code" -eq 0 ]; then ok; else ko "exit code $code"; fi
if [ "$out" = "$base_line" ]; then ok; else ko "statusline output changed: $out"; fi
if [ -f "$LF" ]; then ok; else ko "no $LF"; fi
got=$(jq -c '{f: .five_hour, s: .seven_day}' "$LF" 2>&1)
[ "$got" = '{"f":{"used_percentage":42.5,"resets_at":1794918600},"s":{"used_percentage":7,"resets_at":1794996000}}' ] && ok || ko "content: $got"
w=$(jq -r '.written' "$LF"); [ "$w" -ge "$before" ] 2>/dev/null && ok || ko "written $w older than $before"
private "$LF"
if ls "$T/.cache/regent/"limits.json.tmp.* >/dev/null 2>&1; then ko "temp file left"; else ok; fi

name="a window absent from the input is absent from the file"
snap '{"five_hour":{"used_percentage":10,"resets_at":1794918600}}'
got=$(jq -c 'has("five_hour"), has("seven_day")' "$LF" | tr '\n' ' ')
[ "$got" = "true false " ] && ok || ko "keys: $got"

name="a later input without rate_limits leaves the file as it is"
cp "$LF" "$T/limits.before"; snap ""
cmp -s "$LF" "$T/limits.before" && ok || ko "limits.json changed"

name="REGENT_LIMITS_FILE overrides the path"
out=$(printf '{"rate_limits":{"seven_day":{"used_percentage":3,"resets_at":1}}}' \
  | REGENT_LIMITS_FILE="$T/other/l.json" TMPDIR="$T" HOME="$T" "$BASH" "$SL" 2>&1)
[ "$(jq -r '.seven_day.used_percentage' "$T/other/l.json" 2>/dev/null)" = 3 ] && ok || ko "no snapshot at REGENT_LIMITS_FILE"

echo "statusline tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
