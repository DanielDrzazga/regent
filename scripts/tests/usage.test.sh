#!/usr/bin/env bash
# Tests for scripts/usage.sh — a fixture transcript in a temp directory, no network.
# Usage: bash scripts/tests/usage.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
# The whole suite runs under a comma-decimal locale when the system has one — the script must not depend on it.
for l in pl_PL.UTF-8 de_DE.UTF-8 pl_PL.utf8 de_DE.utf8; do
  if locale -a 2>/dev/null | grep -qx "$l"; then export LC_ALL=$l; break; fi
done
# never the machine's fetched price list (scripts/pricing-fetch.sh): the shipped one, the same everywhere
export REGENT_PRICING_FETCH=0
HERE=$(cd "$(dirname "$0")" && pwd)
USAGE="$HERE/../usage.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/usage-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
# a HOME of its own: the version records (~/.cache/regent/versions/) and the saved options are never the machine's
export HOME="$T/home"
mkdir -p "$HOME"
P="$T/p"
X="$T/trx"
pass=0
fail=0
name=""
out=""
code=0

run() { out=$(cd "$P" && REGENT_TRANSCRIPTS="$X" "$BASH" "$USAGE" --cache "$T/cache" "$@" 2>&1); code=$?; }
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
# the R record of a run ends with the agent type of its last call
expect_last() { printf '%s\n' "$out" | grep -q "^R	$1	.*	$2\$" && ok || bad "run $1: the last call is not by $2"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
# owner-only (no group/other bits); NTFS under Git Bash has no such modes — skipped there
private() {
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ok; return ;; esac
  for f in "$@"; do
    m=$(ls -ld "$f" 2>/dev/null | cut -c5-10)
    [ "$m" = ------ ] || { bad "readable by others: $(ls -ld "$f" 2>&1)"; return; }
  done
  ok
}

mkdir -p "$P/ai/changes/add-login" "$X/s1/subagents"
asst() { # id model ts effort in cache_creation cache_1h cache_read out
  printf '{"parentUuid":"x","message":{"model":"%s","id":"%s","type":"message","role":"assistant","content":[{"type":"text","text":"note \\"model\\":\\"fake\\""}],"usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":%s,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":%s}}},"type":"assistant","timestamp":"%s","effort":"%s","perTurnEffort":"%s"}\n' \
    "$2" "$1" "$5" "$6" "$8" "$9" "$7" "$3" "$4" "$4"
}
{
  printf '{"parentUuid":null,"promptId":"p1","type":"user","message":{"role":"user","content":"<command-message>apply</command-message>\\n<command-name>/regent:apply</command-name>\\n<command-args>add-login --tasks 2</command-args>"},"timestamp":"2026-11-10T10:00:00.000Z"}\n'
  printf '{"promptId":"p1","type":"user","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: C:\\\\Users\\\\x\\\\.claude\\\\plugins\\\\cache\\\\regent\\\\regent\\\\1.5.0\\\\skills\\\\apply"}]},"timestamp":"2026-11-10T10:00:00.100Z"}\n'
  asst msg_a1 claude-opus-5-5 2026-11-10T10:01:00.000Z high 1000 2000 2000 10000 500
  asst msg_a1 claude-opus-5-5 2026-11-10T10:01:00.000Z high 1000 2000 2000 10000 500
  printf '{"promptId":"p1","type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"<command-name>/regent:status</command-name>"}]},"timestamp":"2026-11-10T10:04:00.000Z"}\n'
  printf '{"promptId":"p2","type":"user","message":{"role":"user","content":"yes, continue"},"timestamp":"2026-11-10T10:05:00.000Z"}\n'
  asst msg_a2 claude-opus-5-5 2026-11-10T10:06:00.000Z high 100 0 0 20000 300
  printf '{"promptId":"p3","type":"user","message":{"role":"user","content":"<command-name>/regent:status</command-name>\\n<command-args></command-args>"},"timestamp":"2026-11-10T11:00:00.000Z"}\n'
  asst msg_a3 claude-opus-5-5 2026-11-10T11:01:00.000Z high 9999 0 0 0 9999
} > "$X/s1.jsonl"
printf '{"agentType":"regent:backend-dev","isBuiltIn":false}\n' > "$X/s1/subagents/agent-b.meta.json"
{
  printf '{"promptId":"p1","isSidechain":true,"type":"user","message":{"role":"user","content":"Implement T-02"},"timestamp":"2026-11-10T10:01:30.000Z"}\n'
  asst msg_b1 claude-sonnet-5-5 2026-11-10T10:03:00.000Z medium 50 4000 0 0 800
} > "$X/s1/subagents/agent-b.jsonl"
printf '{"promptId":"q1","type":"user","message":{"role":"user","content":"hello"},"timestamp":"2026-11-10T09:00:00.000Z"}\n' > "$X/s2.jsonl"
tool() { # id name input-json — a tool_use line: the change directory written decides the run of a bugfix
  printf '{"message":{"model":"claude-opus-5-5","id":"%s","type":"message","role":"assistant","content":[{"type":"tool_use","id":"tu_%s","name":"%s","input":%s}],"usage":{"input_tokens":100,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100}},"type":"assistant","timestamp":"2026-11-10T12:01:00.000Z","effort":"high"}\n' "$1" "$1" "$2" "$3"
}
mkdir -p "$P/ai/changes/fix-login"
{
  printf '{"promptId":"r1","type":"user","message":{"role":"user","content":"<command-name>/regent:bugfix</command-name>\\n<command-args>login button does nothing</command-args>"},"timestamp":"2026-11-10T12:00:00.000Z"}\n'
  tool msg_c1 Read '{"file_path":"ai/changes/add-login/proposal.md"}'
  tool msg_c1 Write '{"file_path":"C:\\\\p\\\\ai\\\\changes\\\\fix-login\\\\proposal.md","content":"x"}'
  tool msg_c2 Bash '{"command":"git add ai/changes/fix-login/tasks.md ai/changes/fix-login/design.md"}'
  printf '{"promptId":"r2","type":"user","message":{"role":"user","content":"<command-name>/regent:hotfix</command-name>\\n<command-args>crash</command-args>"},"timestamp":"2026-11-10T13:00:00.000Z"}\n'
  tool msg_c3 Edit '{"file_path":"ai/changes/gone-change/tasks.md"}'
} > "$X/s3.jsonl"

name="wrong usage"
run; expect_code 2

# opus 5.5: 1000*4 + 2000*8 (1h write) + 10000*0.2 + 500*20 = 32000; 100*4 + 20000*0.2 + 300*20 = 10400
# sonnet 5.5 (subagent, 5m write): 50*2 + 4000*2.5 + 800*10 = 18100  → 60500 / 1e6 = 0.0605
name="usage.md: totals of the change"
run add-login; expect_code 0
expect_has '# Usage: add-login'
expect_has '| Cost USD | 0.06 |'
expect_has '| Active seconds | 240 |'
expect_has '| Runs | 1 |'
expect_has '| Prompts | 2 |'
expect_has '| Calls | 3 |'
expect_has '| Input tokens | 1150 |'
expect_has '| Cache write tokens | 6000 |'
expect_has '| Cache read tokens | 30000 |'
expect_has '| Output tokens | 1600 |'
expect_has '| Regent | 1.5.0 |'
expect_has '| Prices | 2026-11-03 |'

name="usage cache is private to the user"
private "$T/cache" "$T/cache"/*.tsv "$T/cache"/*.state

name="usage.md: run and breakdown by model, effort and agent"
expect_has '| 2026-11-10 10:00 | `/regent:apply` | 1.5.0 | 4m | 2 | 3 | 1k | 6k | 30k | 2k | $0.06 |'
expect_not '10:01 | `/regent:apply`'
expect_has '| `/regent:apply` | claude-opus-5-5 | high | main | 2 | 1k | 2k | 30k | 800 | $0.04 |'
expect_has '| `/regent:apply` | claude-sonnet-5-5 | medium | regent:backend-dev | 1 | 50 | 4k | 0 | 800 | $0.02 |'
expect_not '9999'

name="usage.md: agent runs per command and agent, after the existing tables"
expect_has '## Agent runs'
expect_has '| `/regent:apply` | regent:backend-dev | 1 |'
expect_not 'Lower bound'
printf '%s\n' "$out" | awk '/^## By model/ { m = NR } /^## Agent runs/ { a = NR } END { exit !(m && a > m) }' && ok || bad "Agent runs is not the last section"

name="usage.md --shared: tokens, runs and cost stay; no active time, no clock times"
run --shared add-login; expect_code 0
expect_has '| Cost USD | 0.06 |'
expect_has '| Runs | 1 |'
expect_has '| Prompts | 2 |'
expect_has '| Input tokens | 1150 |'
expect_has '| Output tokens | 1600 |'
expect_has '| `/regent:apply` | 1.5.0 | 2 | 3 | 1k | 6k | 30k | 2k | $0.06 |'
expect_has '| `/regent:apply` | claude-opus-5-5 | high | main | 2 | 1k | 2k | 30k | 800 | $0.04 |'
expect_not 'Active'
expect_not 'Started'
expect_not '2026-11-10'
expect_not 'UTC'
if printf '%s\n' "$out" | grep -qE '[0-9]{1,2}:[0-9]{2}'; then bad "clock time in the shared output"; else ok; fi
expect_has '| `/regent:apply` | regent:backend-dev | 1 |'

name="a change without runs"
mkdir -p "$P/ai/changes/other"
run other; expect_code 3

name="a run without a change name — the change directory its calls wrote to"
run fix-login; expect_code 0
expect_has '| 2026-11-10 12:00 | `/regent:bugfix` | ? | 1m | 1 | 2 |'
expect_has '| Calls | 2 |'
expect_not '/regent:hotfix'

name="/regent:propose before its change directory exists — counted once the directory appears"
printf '%s\n' '{"promptId":"n1","type":"user","message":{"role":"user","content":"<command-name>/regent:propose</command-name> <command-args>brand-new</command-args>"},"timestamp":"2026-11-10T14:00:00.000Z"}' > "$X/s4.jsonl"
tool msg_d1 Write '{"file_path":"ai/changes/brand-new/proposal.md","content":"x"}' >> "$X/s4.jsonl"
run brand-new; expect_code 3
run --tsv; expect_not "$(printf '\tbrand-new\t')"
mkdir -p "$P/ai/changes/brand-new"
run brand-new; expect_code 0; expect_has '| Runs | 1 |'

name="tsv records for the dashboard"
run --tsv; expect_code 0
expect_not "$(printf '\tgone-change\t')"
expect_has "$(printf 'R\ts1:p1\tadd-login\t/regent:apply\t1.5.0\ts1\t')"
expect_last s1:p1 main
expect_has "$(printf '\tclaude-sonnet-5-5\tmedium\tregent:backend-dev\t1\t50\t4000\t0\t0\t800\t0.0181')"
# the last column: agent runs — one subagent of the run, none for the session itself
printf '%s\n' "$out" | grep -q "^M	s1:p1	.*	regent:backend-dev	.*	1\$" && ok || bad "the subagent row does not count 1 agent run"
printf '%s\n' "$out" | grep -q "^M	s1:p1	.*	main	.*	0\$" && ok || bad "the main row does not count 0 agent runs"
expect_has "$(printf 'P\t2026-11-03')"
expect_not '/regent:status'

name="archived change matched without its date prefix"
mv "$P/ai/changes/add-login" "$P/ai/changes/archive-tmp"; mkdir -p "$P/ai/changes/archive"
mv "$P/ai/changes/archive-tmp" "$P/ai/changes/archive/2026-11-11-add-login"
run add-login; expect_code 0; expect_has '| Cost USD | 0.06 |'

name="cache: a session whose subagent wrote is parsed again"
sleep 1
asst msg_b2 claude-sonnet-5-5 2026-11-10T10:04:00.000Z medium 0 0 0 0 1000 >> "$X/s1/subagents/agent-b.jsonl"
run add-login; expect_code 0
expect_has '| Output tokens | 2600 |'

name="transcript path with a space (Git Bash: HOME=/c/Users/John Smith) — same result as without"
run add-login; want=$out
cp -R "$X" "$T/trx dir"
out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/trx dir" "$BASH" "$USAGE" --cache "$T/cache sp" add-login 2>&1); code=$?
expect_code 0; expect_has '| Output tokens | 2600 |'
[ "$out" = "$want" ] && ok || bad "output differs from the run without a space"

name="cache: ls -t that puts an older file first (BusyBox: whole seconds) hides no changed session or subagent"
LS="$T/ls"; XL="$T/trx-ls"; CL="$T/cache-ls"; mkdir -p "$LS" "$XL/n1/subagents"
# a fake ls -t: by name, whatever the times
printf '#!/bin/sh\n[ "$1" = -t ] && shift\nfor f in "$1"/*; do echo "$(basename "$f")"; done\n' > "$LS/ls"; chmod +x "$LS/ls"
lsrun() { out=$(cd "$P" && PATH="$LS:$PATH" REGENT_TRANSCRIPTS="$XL" "$BASH" "$USAGE" --cache "$CL" --tsv 2>&1); }
for s in a1 n1; do
  printf '{"promptId":"%s","type":"user","message":{"role":"user","content":"<command-name>/regent:apply</command-name>\\n<command-args>add-login</command-args>"},"timestamp":"2026-11-10T10:00:00.000Z"}\n' "p-$s" > "$XL/$s.jsonl"
  asst "msg_$s" claude-opus-5-5 2026-11-10T10:01:00.000Z high 0 0 0 0 100 >> "$XL/$s.jsonl"
done
echo '{}' > "$XL/n1/subagents/agent-a.jsonl"; echo '{}' > "$XL/n1/subagents/agent-b.jsonl"
touch -t 202611100900 "$XL"/*.jsonl "$XL"/n1/subagents/*.jsonl
lsrun
asst msg_n2 claude-opus-5-5 2026-11-10T10:02:00.000Z high 0 0 0 0 23 >> "$XL/n1.jsonl"; touch -t 203001010000 "$XL/n1.jsonl"
lsrun; printf '%s\n' "$out" | grep '^M.n1:' | grep -q '	123	' && ok || bad "the appended message of n1 is missing"
touch -t 202611100900 "$XL/n1.jsonl"
printf '{"promptId":"p-n1","isSidechain":true,"type":"user","message":{"role":"user","content":"T"},"timestamp":"2026-11-10T10:03:00.000Z"}\n' >> "$XL/n1/subagents/agent-b.jsonl"
asst msg_sb claude-sonnet-5-5 2026-11-10T10:04:00.000Z medium 0 0 0 0 77 >> "$XL/n1/subagents/agent-b.jsonl"; touch -t 203001010000 "$XL/n1/subagents/agent-b.jsonl"
lsrun; printf '%s\n' "$out" | grep '^M.n1:.*sonnet' | grep -q '	77	' && ok || bad "the subagent's message of n1 is missing"

# --- incremental parse: only what was appended is read, with the result of a parse from the start -------
# A fresh transcript directory; cache "inc" follows it parse by parse, cache "full" is thrown away before
# every parse — both must print the same records and hold the same <session>.tsv.
X2="$T/trx2"; CI="$T/cache-inc"; CF="$T/cache-full"
mkdir -p "$X2/i1/subagents"
tsv() { (cd "$P" && REGENT_TRANSCRIPTS="$X2" "$BASH" "$USAGE" --cache "$1" --tsv 2>&1); }
user() { printf '{"promptId":"%s","type":"user","message":{"role":"user","content":"%s"},"timestamp":"%s"}\n' "$1" "$2" "$3"; }
# the incremental cache against a parse from the start: the printed records and every .tsv of the cache
same_as_full() {
  inc=$(tsv "$CI"); rm -rf "$CF"; full=$(tsv "$CF"); out=$(printf 'incremental:\n%s\nfrom the start:\n%s' "$inc" "$full")
  [ "$inc" = "$full" ] && ok || bad "$1: incremental differs from a parse from the start"
  for f in "$CF"/*.tsv; do
    cmp -s "$f" "$CI/${f##*/}" || { bad "$1: ${f##*/} differs from a parse from the start"; return; }
  done
  ok
}
{
  user p1 '<command-name>/regent:apply</command-name>\\n<command-args>add-login</command-args>' 2026-11-12T10:00:00.000Z
  asst msg_i1 claude-opus-5-5 2026-11-12T10:01:00.000Z high 1000 0 0 0 500
  tool msg_i2 Write '{"file_path":"ai/changes/fix-login/a.md"}'
} > "$X2/i1.jsonl"
printf '{"agentType":"regent:backend-dev"}\n' > "$X2/i1/subagents/agent-m.meta.json"
{
  printf '{"promptId":"p1","isSidechain":true,"type":"user","message":{"role":"user","content":"T-01"},"timestamp":"2026-11-12T10:01:30.000Z"}\n'
  asst msg_m1 claude-sonnet-5-5 2026-11-12T10:02:00.000Z medium 10 0 0 0 100
} > "$X2/i1/subagents/agent-m.jsonl"

name="incremental: the first parse keeps a state per session"
out=$(tsv "$CI"); code=$?; expect_code 0
expect_has "$(printf 'R\ti1:p1\tadd-login\t/regent:apply\t')"
expect_last i1:p1 regent:backend-dev
[ -s "$CI/i1.state" ] && ok || bad "no i1.state in the cache"
[ "$(tail -n 1 "$CI/i1.state")" = E ] && ok || bad "i1.state has no closing record"

name="incremental: nothing appended — the same records, the state untouched"
before=$(cksum < "$CI/i1.state"); first=$out
out=$(tsv "$CI"); [ "$out" = "$first" ] && ok || bad "records changed without a new line"
[ "$before" = "$(cksum < "$CI/i1.state")" ] && ok || bad "state rewritten without a new line"

name="incremental: lines appended to the session and to a subagent, new subagents before and after it"
{
  asst msg_i1 claude-opus-5-5 2026-11-12T10:03:00.000Z high 1000 0 0 0 500
  asst msg_i3 claude-opus-5-5 2026-11-12T10:04:00.000Z high 200 0 0 50 70
  user p2 'go on' 2026-11-12T10:10:00.000Z
  asst msg_i4 claude-opus-5-5 2026-11-12T10:12:00.000Z xhigh 300 0 0 0 30
  tool msg_i5 Edit '{"file_path":"ai/changes/fix-login/b.md"}'
  user p3 '<command-name>/regent:verify</command-name>\\n<command-args>add-login</command-args>' 2026-11-12T11:00:00.000Z
  asst msg_i6 claude-opus-5-5 2026-11-12T11:02:00.000Z high 40 0 0 0 4
} >> "$X2/i1.jsonl"
asst msg_m2 claude-sonnet-5-5 2026-11-12T10:05:00.000Z medium 20 0 0 0 200 >> "$X2/i1/subagents/agent-m.jsonl"
# agent-a sorts before the subagent parsed earlier and is of the same type; agent-z is of another type
printf '{"agentType":"regent:backend-dev"}\n' > "$X2/i1/subagents/agent-a.meta.json"
{ printf '{"promptId":"p2","type":"user","message":{"role":"user","content":"T-02"}}\n'; asst msg_a1 claude-sonnet-5-5 2026-11-12T10:11:00.000Z medium 5 0 0 0 50
  tool msg_a2 Bash '{"command":"git add ai/changes/add-login/tasks.md ai/changes/add-login/x.md"}'; } > "$X2/i1/subagents/agent-a.jsonl"
{ printf '{"promptId":"p3","type":"user","message":{"role":"user","content":"review"}}\n'; asst msg_z1 claude-opus-5-5 2026-11-12T11:01:00.000Z high 7 0 0 0 70; } > "$X2/i1/subagents/agent-z.jsonl"
same_as_full "appended"
out=$(tsv "$CI")
# the tool lines of the fixture carry 2026-11-10 12:01 — the run starts at its earliest call
expect_has "$(printf 'R\ti1:p1\tadd-login\t/regent:apply\t\ti1\t1794312060\t1794478320\t420\t2')"
expect_last i1:p1 main
expect_last i1:p3 main
expect_has "$(printf 'M\ti1:p1\tclaude-opus-5-5\thigh\tmain\t4\t1400\t0\t0\t50\t770\t')"
expect_has "$(printf 'M\ti1:p1\tclaude-opus-5-5\txhigh\tmain\t1\t300\t')"
expect_has "$(printf 'M\ti1:p1\tclaude-sonnet-5-5\tmedium\tregent:backend-dev\t3\t35\t0\t0\t0\t350\t')"
expect_has "$(printf 'M\ti1:p1\tclaude-opus-5-5\thigh\tregent:backend-dev\t1\t100\t')"
expect_has "$(printf 'M\ti1:p3\tclaude-opus-5-5\thigh\tsubagent\t1\t7\t')"
# agent runs: agent-m and agent-a in run p1 (agent-a also called opus: counted in its first row only), agent-z in p3
# M row and its agent runs (the last column, after the cost)
expect_runs() { printf '%s\n' "$out" | grep -q "^M	$1	.*	$2\$" && ok || bad "$1: not $2 agent runs"; }
expect_runs "i1:p1	claude-sonnet-5-5	medium	regent:backend-dev	3	35" 2
expect_runs "i1:p1	claude-opus-5-5	high	regent:backend-dev	1	100" 0
expect_runs "i1:p3	claude-opus-5-5	high	subagent	1	7" 1
expect_runs "i1:p1	claude-opus-5-5	high	main	4" 0

name="incremental: a subagent resumed by a later prompt of the same run is one agent run"
{ printf '{"promptId":"p2","isSidechain":true,"type":"user","message":{"role":"user","content":"answers"},"timestamp":"2026-11-12T10:13:00.000Z"}\n'
  asst msg_m3 claude-sonnet-5-5 2026-11-12T10:14:00.000Z medium 1 0 0 0 10; } >> "$X2/i1/subagents/agent-m.jsonl"
same_as_full "resumed subagent"
out=$(tsv "$CI"); expect_has "$(printf 'M\ti1:p1\tclaude-sonnet-5-5\tmedium\tregent:backend-dev\t4\t36\t')"
expect_runs "i1:p1	claude-sonnet-5-5	medium	regent:backend-dev	4	36" 2

name="cache of an older version: every .tsv written again with agent runs; a session whose transcript is gone is unknown"
want=$(tsv "$CI")
for f in "$CI"/*.tsv; do awk 'BEGIN { FS = OFS = "\t" } $1 == "M" { NF = 11 } 1' "$f" > "$f.old" && mv -f "$f.old" "$f"; done
printf 'S\tgone:p1\t/regent:apply\tadd-login\t1.4.0\tgone\t1794312000\t1794312060\t60\t1\tregent:backend-dev\nM\tgone:p1\tclaude-opus-5-5\thigh\tregent:backend-dev\t1\t1\t0\t0\t0\t1\n' > "$CI/gone.tsv"
rm -f "$CI/.version"
out=$(tsv "$CI")
expect_has "$(printf 'M\tgone:p1\tclaude-opus-5-5\thigh\tregent:backend-dev\t1\t1\t0\t0\t0\t1\t0.0000\t-')"
[ "$(printf '%s\n' "$out" | grep -v '^[RM]	gone:')" = "$want" ] && ok || bad "the sessions still there differ from before"
[ "$(cat "$CI/.version")" = 3 ] && ok || bad "the cache version was not written"
rm -f "$CI/gone.tsv"
# a subagent that got ahead of its prompt: its calls wait for the prompt to reach the session transcript
{ printf '{"promptId":"p9","type":"user","message":{"role":"user","content":"T-03"}}\n'; asst msg_y1 claude-sonnet-5-5 2026-11-12T11:02:30.000Z low 9 0 0 0 90; } > "$X2/i1/subagents/agent-y.jsonl"
same_as_full "a subagent ahead of its prompt"
out=$(tsv "$CI"); expect_not "$(printf '\tlow\t')"
user p9 'and the next task' 2026-11-12T11:02:20.000Z >> "$X2/i1.jsonl"
same_as_full "the prompt arrived"
out=$(tsv "$CI"); expect_has "$(printf 'M\ti1:p3\tclaude-sonnet-5-5\tlow\tsubagent\t1\t9\t0\t0\t0\t90\t')"

name="incremental: a last line without its newline is not consumed"
want=$out
half=$(asst msg_i7 claude-opus-5-5 2026-11-12T11:03:00.000Z high 7000 0 0 0 9000)
printf '%s' "${half%%000,\"cache_creation*}" >> "$X2/i1.jsonl"
out=$(tsv "$CI"); [ "$out" = "$want" ] && ok || bad "a half-written line changed the records"
# the subagents go on while the session transcript waits for the rest of its line
asst msg_z2 claude-opus-5-5 2026-11-12T11:03:30.000Z high 1 0 0 0 1 >> "$X2/i1/subagents/agent-z.jsonl"
same_as_full "half a line"
out=$(tsv "$CI"); expect_has "$(printf 'M\ti1:p3\tclaude-opus-5-5\thigh\tsubagent\t2\t8\t')"; expect_not "$(printf '\t9000\t')"
expect_last i1:p3 subagent
printf '%s\n' "${half#*\"input_tokens\":7}" >> "$X2/i1.jsonl"
same_as_full "the line completed"
out=$(tsv "$CI")
expect_has "$(printf 'M\ti1:p3\tclaude-opus-5-5\thigh\tmain\t2\t7040\t0\t0\t0\t9004\t')"
expect_has "$(printf 'M\ti1:p3\tclaude-opus-5-5\thigh\tsubagent\t2\t8\t')"

name="incremental: a session without a /regent: command gets one later"
user q1 'hello' 2026-11-12T12:00:00.000Z > "$X2/i2.jsonl"
out=$(tsv "$CI"); [ ! -e "$CI/i2.state" ] && ok || bad "a session without a /regent: command was parsed"
{ user q2 '<command-name>/regent:bugfix</command-name>\\n<command-args>fix-login</command-args>' 2026-11-12T12:01:00.000Z
  asst msg_j1 claude-opus-5-5 2026-11-12T12:02:00.000Z high 11 0 0 0 22; } >> "$X2/i2.jsonl"
same_as_full "a command in a later line"
out=$(tsv "$CI"); expect_has "$(printf 'R\ti2:q2\tfix-login\t/regent:bugfix\t')"

name="incremental: the parsed part of a transcript is not read again (transcripts only grow)"
# an edit inside the parsed part, same size: a parse from the start sees it, the next incremental parse must not
sed 's/"output_tokens":500,/"output_tokens":999,/' "$X2/i1.jsonl" > "$T/i1.edited"
[ "$(wc -c < "$T/i1.edited")" -eq "$(wc -c < "$X2/i1.jsonl")" ] && ! cmp -s "$T/i1.edited" "$X2/i1.jsonl" && ok || bad "fixture: the edit must keep the size"
cat "$T/i1.edited" > "$X2/i1.jsonl"
asst msg_i8 claude-opus-5-5 2026-11-12T11:04:00.000Z high 1 0 0 0 1 >> "$X2/i1.jsonl"
out=$(tsv "$CI")
expect_has "$(printf 'M\ti1:p1\tclaude-opus-5-5\thigh\tmain\t4\t1400\t0\t0\t50\t770\t')"
expect_has "$(printf 'M\ti1:p3\tclaude-opus-5-5\thigh\tmain\t3\t7041\t0\t0\t0\t9005\t')"
rm -rf "$CF"; out=$(tsv "$CF")
expect_has "$(printf 'M\ti1:p1\tclaude-opus-5-5\thigh\tmain\t4\t1400\t0\t0\t50\t1269\t')"

name="incremental: a truncated transcript — parsed from the start"
{
  user p1 '<command-name>/regent:verify</command-name>\\n<command-args>fix-login</command-args>' 2026-11-13T10:00:00.000Z
  asst msg_t1 claude-opus-5-5 2026-11-13T10:01:00.000Z high 3 0 0 0 33
} > "$X2/i1.jsonl"
same_as_full "truncated"
out=$(tsv "$CI")
expect_has "$(printf 'R\ti1:p1\tfix-login\t/regent:verify\t')"
expect_not "$(printf 'R\ti1:p1\tadd-login\t/regent:apply\t')"
expect_not "$(printf '\t7041\t')"

name="incremental: a transcript replaced by a longer one — parsed from the start"
{
  user p1 '<command-name>/regent:apply</command-name>\\n<command-args>brand-new</command-args>' 2026-11-14T10:00:00.000Z
  asst msg_r1 claude-opus-5-5 2026-11-14T10:01:00.000Z high 4 0 0 0 44
  asst msg_r2 claude-opus-5-5 2026-11-14T10:02:00.000Z high 5 0 0 0 55
  asst msg_r3 claude-opus-5-5 2026-11-14T10:03:00.000Z high 6 0 0 0 66
} > "$X2/i1.jsonl"
same_as_full "replaced"
out=$(tsv "$CI")
expect_has "$(printf 'R\ti1:p1\tbrand-new\t/regent:apply\t')"
expect_not "$(printf 'R\ti1:p1\tfix-login\t/regent:verify\t')"
expect_has "$(printf 'M\ti1:p1\tclaude-opus-5-5\thigh\tmain\t3\t15\t0\t0\t0\t165\t')"

name="incremental: a subagent transcript that is gone — parsed from the start"
rm -f "$X2/i1/subagents/agent-a.jsonl" "$X2/i1/subagents/agent-a.meta.json"
asst msg_r4 claude-opus-5-5 2026-11-14T10:04:00.000Z high 1 0 0 0 1 >> "$X2/i1.jsonl"
same_as_full "subagent gone"

name="incremental: a state cut off while written — parsed from the start"
sed '$d' "$CI/i1.state" > "$T/i1.state"; cat "$T/i1.state" > "$CI/i1.state"
asst msg_r5 claude-opus-5-5 2026-11-14T10:05:00.000Z high 1 0 0 0 1 >> "$X2/i1.jsonl"
same_as_full "state without its closing record"
[ "$(tail -n 1 "$CI/i1.state")" = E ] && ok || bad "the state was not written again"

name="a parse in progress on the same cache — this run waits, then uses the cache as it is"
mkdir "$CI/.parse.lock"
asst msg_r6 claude-opus-5-5 2026-11-14T10:06:00.000Z high 1 0 0 0 1 >> "$X2/i1.jsonl"
want=$out; out=$(tsv "$CI"); code=$?; expect_code 0
expect_has "$(printf 'R\ti1:p1\tbrand-new\t/regent:apply\t')"
expect_not "$(printf '\tmain\t6\t')"
[ -d "$CI/.parse.lock" ] && ok || bad "the lock of another parse was removed"
rmdir "$CI/.parse.lock"
same_as_full "after the lock"
[ ! -e "$CI/.parse.lock" ] && ok || bad "lock left after the parse"

name="usage.md: agent runs from a cache of an older version — a run it cannot count is left out, no count: no section"
CO="$T/cache-old"; mkdir -p "$CO" "$P/ai/changes/old-change"
printf '2\n' > "$CO/.version"
{ printf 'S\to:1\t/regent:propose\told-change\t1.4.0\to\t1794312000\t1794312060\t60\t1\tmain\n'
  printf 'S\to:2\t/regent:apply\told-change\t1.4.0\to\t1794312100\t1794312160\t60\t1\tmain\n'
  printf 'S\to:3\t/regent:verify\told-change\t1.4.0\to\t1794312200\t1794312260\t60\t1\tmain\n'
  printf 'M\to:1\tclaude-opus-5-5\thigh\tmain\t1\t1\t0\t0\t0\t1\n'
  printf 'M\to:1\tclaude-opus-5-5\thigh\tregent:spec-writer\t1\t1\t0\t0\t0\t1\n'
  printf 'M\to:2\tclaude-opus-5-5\thigh\tregent:backend-dev\t1\t1\t0\t0\t0\t1\t2\n'
  printf 'M\to:3\tclaude-opus-5-5\thigh\tregent:qa-engineer\t1\t1\t0\t0\t0\t1\t1\n'
  printf 'M\to:3\tclaude-opus-5-5\thigh\tregent:code-reviewer\t1\t1\t0\t0\t0\t1\t0\n'
} > "$CO/o.tsv"
out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/none" "$BASH" "$USAGE" --cache "$CO" --shared old-change 2>&1); code=$?; expect_code 0
expect_has 'Lower bound: 1 of 3 runs were measured before agent runs were counted.'
expect_has '| `/regent:apply` | regent:backend-dev | 2 |'
expect_has '| `/regent:verify` | regent:qa-engineer | 1 |'
expect_not '| `/regent:propose` | regent:spec-writer |'
expect_not '| `/regent:verify` | regent:code-reviewer |'
grep -v '^M	o:[23]' "$CO/o.tsv" > "$CO/o.new" && mv -f "$CO/o.new" "$CO/o.tsv"
out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/none" "$BASH" "$USAGE" --cache "$CO" old-change 2>&1); code=$?; expect_code 0
expect_has 'Lower bound: 1 of 3 runs'
expect_has 'No run launched a subagent.'
expect_not '| Command | Agent | Runs |'
grep -v '^S	o:[23]' "$CO/o.tsv" > "$CO/o.new" && mv -f "$CO/o.new" "$CO/o.tsv"
out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/none" "$BASH" "$USAGE" --cache "$CO" old-change 2>&1); code=$?; expect_code 0
expect_has '## By model, effort and agent'
expect_not 'Agent runs'

# --- a run listed once: Claude Code's api-request-blob records repeat the request, the /regent: command included ---
X3="$T/trx3"; C3="$T/cache-blob"
mkdir -p "$X3" "$P/ai/changes/blob-change"
blob() { # role text — a request message as Claude Code 2.1.323 writes it: led by its type, no promptId, no timestamp
  printf '{"type":"api-request-blob","sessionId":"b1","hash":"h%s","message":{"role":"%s","content":[{"type":"text","text":"%s"}]}}\n' "$RANDOM" "$1" "$2"
}
{
  user v1 '<command-message>regent:verify</command-message>\\n<command-name>/regent:verify</command-name>\\n<command-args>blob-change</command-args>' 2026-11-15T10:00:00.000Z
  blob user '<command-message>regent:verify</command-message>\\n<command-name>/regent:verify</command-name>\\n<command-args>blob-change</command-args>'
  blob assistant 'checking'
  asst msg_v1 claude-opus-5-5 2026-11-15T10:01:00.000Z high 100 0 0 0 10
} > "$X3/b1.jsonl"
tsv3() { (cd "$P" && REGENT_TRANSCRIPTS="$X3" "$BASH" "$USAGE" --cache "$C3" "$@" 2>&1); }

name="api-request-blob: the run of a /regent: command is listed once, with its calls"
out=$(tsv3 --tsv); code=$?; expect_code 0
[ "$(printf '%s\n' "$out" | grep -c '^R	b1:v1	')" -eq 1 ] && ok || bad "run b1:v1 not listed exactly once"
[ "$(grep -c '^S	b1:v1	' "$C3/b1.tsv")" -eq 1 ] && ok || bad "b1.tsv lists run b1:v1 more than once"
expect_has "$(printf 'M\tb1:v1\tclaude-opus-5-5\thigh\tmain\t1\t100\t')"
out=$(tsv3 blob-change); code=$?; expect_code 0
expect_has '| Runs | 1 |'
expect_has '| Calls | 1 |'

name="a hand-back of a background subagent (a prompt of meta lines only): its calls go to the run, no prompt"
{
  printf '{"promptId":"v2","type":"user","isMeta":true,"message":{"role":"user","content":"<agent-message from=\\"a1\\">done</agent-message>"},"timestamp":"2026-11-15T10:05:00.000Z"}\n'
  blob user '<agent-message from=\\"a1\\">done</agent-message>'
  asst msg_v3 claude-opus-5-5 2026-11-15T10:06:00.000Z high 20 0 0 0 2
} >> "$X3/b1.jsonl"
out=$(tsv3 --tsv)
expect_has "$(printf 'M\tb1:v1\tclaude-opus-5-5\thigh\tmain\t2\t120\t')"
printf '%s\n' "$out" | grep -q "^R	b1:v1	blob-change	/regent:verify		b1	.*	1	main\$" && ok || bad "the hand-back counted as a prompt"
rm -rf "$T/cache-blob-full"; full=$(cd "$P" && REGENT_TRANSCRIPTS="$X3" "$BASH" "$USAGE" --cache "$T/cache-blob-full" --tsv 2>&1)
[ "$out" = "$full" ] && ok || bad "incremental differs from a parse from the start"

name="a cache of an older parse that lists a run twice (state version 1) — parsed again from the start"
want=$out
{ printf 'V\t1\n'; sed '1d' "$C3/b1.state" | awk '{ print } $1 == "N" { print }'; } > "$T/b1.state" && cat "$T/b1.state" > "$C3/b1.state"
awk '{ print } $1 == "S" { print }' "$C3/b1.tsv" > "$T/b1.tsv" && cat "$T/b1.tsv" > "$C3/b1.tsv"
[ "$(grep -c '^S	b1:v1	' "$C3/b1.tsv")" -eq 2 ] && ok || bad "fixture: b1.tsv must list the run twice"
out=$(tsv3 --tsv)
[ "$(printf '%s\n' "$out" | grep -c '^R	b1:v1	')" -eq 1 ] && ok || bad "a .tsv listing a run twice gives two R records"
rm -f "$C3/.version"
out=$(tsv3 --tsv)
[ "$out" = "$want" ] && ok || bad "records differ from a parse from the start"
[ "$(grep -c '^S	b1:v1	' "$C3/b1.tsv")" -eq 1 ] && ok || bad "the run is still twice in b1.tsv"
[ "$(head -n 1 "$C3/b1.state")" = "$(printf 'V\t2')" ] && [ "$(grep -c '^N	b1:v1$' "$C3/b1.state")" -eq 1 ] && ok || bad "b1.state not written again from the start"

name="a .tsv of an older parse whose transcript is gone, listing a run twice — one R record"
rm -f "$X3/b1.jsonl"
awk '{ print } $1 == "S" { print }' "$C3/b1.tsv" > "$T/b1.tsv" && cat "$T/b1.tsv" > "$C3/b1.tsv"
out=$(tsv3 --tsv)
[ "$(printf '%s\n' "$out" | grep -c '^R	b1:v1	')" -eq 1 ] && ok || bad "a gone session's .tsv gives the run twice"
out=$(tsv3 blob-change); expect_has '| Runs | 1 |'

# --- Regent version: the skill path, else the record of the session start (scripts/hooks/run-version.sh) ---
# A directory marketplace, --plugin-dir or a cache named after a commit has no version in the skill path. The
# records lie under the key of the transcript directory: here REGENT_TRANSCRIPTS=…/trx4 → versions/trx4/.
X4="$T/trx4"; C4="$T/cache-ver"; C4F="$T/cache-ver-full"; VV="$HOME/.cache/regent/versions/trx4"
mkdir -p "$X4" "$VV" "$P/ai/changes/ver-a" "$P/ai/changes/ver-b" "$P/ai/changes/ver-c" "$P/ai/changes/ver-d" "$P/ai/changes/ver-e"
tsv4() { (cd "$P" && REGENT_TRANSCRIPTS="$X4" "$BASH" "$USAGE" --cache "$1" "${@:2}" 2>&1); }
skill() { # prompt path ts — the meta line of a loaded skill, its base directory
  printf '{"promptId":"%s","type":"user","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: %s"}]},"timestamp":"%s"}\n' "$1" "$2" "$3"
}
# 2026-11-16 09:40 / 12:13:20 UTC — before the first run (10:00) and between it and the last (13:00)
E0940=1794822000; E1213=1794830000
{
  user a1 '<command-name>/regent:apply</command-name>\\n<command-args>ver-a</command-args>' 2026-11-16T10:00:00.000Z
  skill a1 /Users/x/_Private/regent/skills/apply 2026-11-16T10:00:00.100Z
  asst msg_va1 claude-opus-5-5 2026-11-16T10:01:00.000Z high 10 0 0 0 1
} > "$X4/d1.jsonl"
printf '%s\t1.7.0\n' "$E0940" > "$VV/d1"
{
  user b1 '<command-name>/regent:apply</command-name>\\n<command-args>ver-b</command-args>' 2026-11-16T10:00:00.000Z
  skill b1 /Users/x/.claude/plugins/cache/regent/regent/1.5.0/skills/apply 2026-11-16T10:00:00.100Z
  asst msg_vb1 claude-opus-5-5 2026-11-16T10:01:00.000Z high 10 0 0 0 1
} > "$X4/d2.jsonl"
printf '%s\t1.7.0\n' "$E0940" > "$VV/d2"
{
  user c1 '<command-name>/regent:apply</command-name>\\n<command-args>ver-c</command-args>' 2026-11-16T10:00:00.000Z
  skill c1 /Users/x/.claude/plugins/cache/regent/regent/0123456789ab/skills/apply 2026-11-16T10:00:00.100Z
  asst msg_vc1 claude-opus-5-5 2026-11-16T10:01:00.000Z high 10 0 0 0 1
} > "$X4/d3.jsonl"
# d4: started with 1.6.0 at 09:40, resumed after an update to 1.7.0 at 12:13:20; malformed lines in between,
# the last one cut off without its newline
{
  user d0 '<command-name>/regent:propose</command-name>\\n<command-args>ver-d</command-args>' 2026-11-16T09:00:00.000Z
  asst msg_vd0 claude-opus-5-5 2026-11-16T09:01:00.000Z high 10 0 0 0 1
  user d1 '<command-name>/regent:apply</command-name>\\n<command-args>ver-d</command-args>' 2026-11-16T10:00:00.000Z
  skill d1 /Users/x/_Private/regent/skills/apply 2026-11-16T10:00:00.100Z
  asst msg_vd1 claude-opus-5-5 2026-11-16T10:01:00.000Z high 10 0 0 0 1
} > "$X4/d4.jsonl"
printf '%s\t1.6.0\ngarbage\n%s\t\nabc\t9.9.9\n%s\t9.9.9 beta\n%s\t9.9/9\n' "$E0940" "$((E0940 + 60))" "$((E0940 + 120))" "$((E0940 + 180))" > "$VV/d4"

name="Regent version: a directory install — the record of the session start"
out=$(tsv4 "$C4" --tsv); code=$?; expect_code 0
expect_has "$(printf 'R\td1:a1\tver-a\t/regent:apply\t1.7.0\td1\t')"
out=$(tsv4 "$C4" ver-a); expect_has '| Regent | 1.7.0 |'
expect_has '| `/regent:apply` | 1.7.0 |'

name="Regent version: the skill path wins over the record"
out=$(tsv4 "$C4" --tsv)
expect_has "$(printf 'R\td2:b1\tver-b\t/regent:apply\t1.5.0\td2\t')"

name="Regent version: no record and no version in the path (a cache named after a commit) — unknown"
expect_has "$(printf 'R\td3:c1\tver-c\t/regent:apply\t\td3\t')"
out=$(tsv4 "$C4" ver-c); expect_has '| Regent | ? |'
expect_has '| `/regent:apply` | ? |'

name="Regent version: per run by the record time; malformed records skipped; a run before every record — unknown"
out=$(tsv4 "$C4" --tsv)
expect_has "$(printf 'R\td4:d0\tver-d\t/regent:propose\t\td4\t')"
expect_has "$(printf 'R\td4:d1\tver-d\t/regent:apply\t1.6.0\td4\t')"
expect_not '9.9.9'
# resumed after the update: a new record, then a run
printf '%s\t1.7.0\n%s' "$E1213" "$((E1213 + 5))" >> "$VV/d4"
{
  user d2 '<command-name>/regent:verify</command-name>\\n<command-args>ver-d</command-args>' 2026-11-16T13:00:00.000Z
  skill d2 /Users/x/_Private/regent/skills/verify 2026-11-16T13:00:00.100Z
  asst msg_vd2 claude-opus-5-5 2026-11-16T13:01:00.000Z high 10 0 0 0 1
} >> "$X4/d4.jsonl"
out=$(tsv4 "$C4" --tsv)
expect_has "$(printf 'R\td4:d1\tver-d\t/regent:apply\t1.6.0\td4\t')"
expect_has "$(printf 'R\td4:d2\tver-d\t/regent:verify\t1.7.0\td4\t')"
# the run before every record stays unknown — the record of the resume does not reach back
expect_has "$(printf 'R\td4:d0\tver-d\t/regent:propose\t\td4\t')"
out=$(tsv4 "$C4" ver-d); expect_has '| Regent | 1.6.0/1.7.0 |'
expect_has '| `/regent:propose` | ? |'
# the only record after the run (d5:e1 at 10:00, the record at 12:13:20): unknown
printf '%s\t1.7.0\n' "$E1213" > "$VV/d5"
{
  user e1 '<command-name>/regent:apply</command-name>\\n<command-args>ver-e</command-args>' 2026-11-16T10:00:00.000Z
  asst msg_ve1 claude-opus-5-5 2026-11-16T10:01:00.000Z high 10 0 0 0 1
} > "$X4/d5.jsonl"
out=$(tsv4 "$C4" --tsv)
expect_has "$(printf 'R\td5:e1\tver-e\t/regent:apply\t\td5\t')"

name="Regent version: a skill path found by a later parse still wins over the record"
{
  user e2 '<command-name>/regent:verify</command-name>\\n<command-args>ver-e</command-args>' 2026-11-16T14:00:00.000Z
} >> "$X4/d5.jsonl"
out=$(tsv4 "$C4" --tsv)
expect_has "$(printf 'R\td5:e2\tver-e\t/regent:verify\t1.7.0\td5\t')"
{
  skill e2 /Users/x/.claude/plugins/cache/regent/regent/1.5.0/skills/verify 2026-11-16T14:00:00.100Z
  asst msg_ve2 claude-opus-5-5 2026-11-16T14:01:00.000Z high 10 0 0 0 1
} >> "$X4/d5.jsonl"
out=$(tsv4 "$C4" --tsv)
expect_has "$(printf 'R\td5:e2\tver-e\t/regent:verify\t1.5.0\td5\t')"
expect_has "$(printf 'R\td5:e1\tver-e\t/regent:apply\t\td5\t')"

name="Regent version: incremental parse = parse from the start; the record is not kept in the state"
inc=$(tsv4 "$C4" --tsv); rm -rf "$C4F"; full=$(tsv4 "$C4F" --tsv); out=$(printf 'incremental:\n%s\nfrom the start:\n%s' "$inc" "$full")
[ "$inc" = "$full" ] && ok || bad "incremental differs from a parse from the start"
for f in "$C4F"/*.tsv; do cmp -s "$f" "$C4/${f##*/}" || bad "${f##*/} differs from a parse from the start"; done
out=$(grep -h '^R' "$C4"/*.state)
expect_not '1.7.0'
expect_not '1.6.0'
printf '%s\n' "$out" | grep -q "^R	d5:e2	/regent:verify	ver-e	1.5.0	" && ok || bad "the path version of d5:e2 not in the state"

# --- SDD directory: dir in .claude/regent.conf ------------------------------------------------------------------------------
name="dir=docs/sdd — a run is matched to the change directory it wrote under docs/sdd/ (either slash), not under ai/"
DP="$T/dirp"; XD="$T/trx-dir"; mkdir -p "$DP/docs/sdd/changes/fix-sdd" "$XD"
mkdir -p "$DP/.claude"; printf 'dir=docs/sdd\n' > "$DP/.claude/regent.conf"
{
  printf '{"promptId":"d1","type":"user","message":{"role":"user","content":"<command-name>/regent:bugfix</command-name>\\n<command-args>crash on save</command-args>"},"timestamp":"2026-11-10T12:00:00.000Z"}\n'
  tool msg_e1 Write '{"file_path":"C:\\\\p\\\\docs\\\\sdd\\\\changes\\\\fix-sdd\\\\proposal.md","content":"x"}'
  tool msg_e2 Bash '{"command":"git add docs/sdd/changes/fix-sdd/tasks.md"}'
  printf '{"promptId":"d2","type":"user","message":{"role":"user","content":"<command-name>/regent:hotfix</command-name>\\n<command-args>crash</command-args>"},"timestamp":"2026-11-10T13:00:00.000Z"}\n'
  tool msg_e3 Edit '{"file_path":"ai/changes/fix-sdd/tasks.md"}'
} > "$XD/s1.jsonl"
out=$(cd "$DP" && REGENT_TRANSCRIPTS="$XD" "$BASH" "$USAGE" --cache "$T/cache-dir" fix-sdd 2>&1); code=$?
expect_code 0; expect_has '| `/regent:bugfix` |'; expect_has '| Calls | 2 |'; expect_not '/regent:hotfix'
name="dir=docs/sdd without docs/sdd/ — exit 2 naming it"
mkdir -p "$DP/.claude"; printf 'dir=docs/none\n' > "$DP/.claude/regent.conf"
out=$(cd "$DP" && REGENT_TRANSCRIPTS="$XD" "$BASH" "$USAGE" --cache "$T/cache-dir" fix-sdd 2>&1); code=$?
expect_code 2; expect_has 'ERROR no docs/none/ directory'

# --- the transcripts of autopilot worktrees: the project's own directory, every live worktree's, and every directory
# under <CLAUDE_CONFIG_DIR>/projects/ whose name starts with the slug of <AP>/<project>-<cksum of the root>/wt/ ---------------
AR="$T/aproot"; ACC="$AR/cc"; AAP="$AR/ap"; AJ="$ACC/projects"; APROJ="$AR/proj"
mkdir -p "$APROJ/ai/changes/a1" "$AJ" "$AAP"
git -C "$APROJ" -c init.defaultBranch=main init -q 2>/dev/null
touch "$APROJ/ai/changes/a1/proposal.md"; git -C "$APROJ" add ai; git -C "$APROJ" -c user.name=t -c user.email=t@t commit -qm init
slug() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }
# the slug of <AP>/<project>-<cksum>/wt/ ($1: the AP directory)
aprefixof() { slug "$1/proj-$(printf '%s\n' "$APROJ" | cksum | cut -d' ' -f1)/wt/"; }
aprefix() { aprefixof "$AAP"; }
# usage.sh of the autopilot fixture, from directory $1 (REGENT_TRANSCRIPTS is unset: the discovery is on)
aus() { (cd "$1" && CLAUDE_CONFIG_DIR="$ACC" REGENT_AUTOPILOT_HOME="$AAP" "$BASH" "$USAGE" --cache "$2" "${@:3}" 2>&1); }
# a session: directory, id, command, its arguments, time
arun() { mkdir -p "$1"; { user p1 "<command-name>/regent:$3</command-name>\\\\n<command-args>$4</command-args>" "$5"
  asst "msg_$2" claude-opus-5-5 "$5" high 10 0 0 0 5; } > "$1/$2.jsonl"; }
APD="$AJ/$(aprefix)7-feat"; OWN="$AJ/$(slug "$APROJ")"
arun "$OWN" own1 apply a1 2026-11-20T10:00:00.000Z
arun "$APD" ap1 apply 7-feat 2026-11-20T11:00:00.000Z

name="autopilot: the project's directory and the one of a worktree that is gone (none on disk) — both in --tsv"
out=$(aus "$APROJ" "$AR/c1" --tsv); code=$?
expect_code 0; expect_has "$(printf 'R\town1:p1\ta1\t/regent:apply\t')"; expect_has "$(printf 'R\tap1:p1\t7-feat\t/regent:apply\t')"
name="autopilot: usage.sh 7-feat — the change is named by the worktree directory, exit 0"
out=$(aus "$APROJ" "$AR/c1" 7-feat); code=$?
expect_code 0; expect_has '| Runs | 1 |'

name="autopilot: an _archive-<change> session is attributed to the change (one on disk, one not)"
arun "$AJ/$(aprefix)-archive-a1" ar1 archive a1 2026-11-20T12:00:00.000Z
arun "$AJ/$(aprefix)-archive-gone1" ar2 archive gone1 2026-11-20T12:30:00.000Z
out=$(aus "$APROJ" "$AR/c1" --tsv); code=$?
expect_has "$(printf 'R\tar1:p1\ta1\t/regent:archive\t')"; expect_has "$(printf 'R\tar2:p1\tgone1\t/regent:archive\t')"

name="autopilot: a project whose path only starts with the same name (proj-2), another checksum — not counted"
arun "$AJ/$(slug "$APROJ-2")" other1 apply a1 2026-11-20T13:00:00.000Z
arun "$AJ/$(slug "$AAP/proj-1-wt-")9" other2 apply a1 2026-11-20T13:30:00.000Z
out=$(aus "$APROJ" "$AR/c1" --tsv); code=$?
expect_has "$(printf 'R\town1:p1\t')"; expect_not 'other1:'; expect_not 'other2:'

name="autopilot: a live worktree — its slug is read, its change counted; the same from inside the worktree"
git -C "$APROJ" worktree add -q "$AR/wt-x" -b wt-x 2>/dev/null; mkdir -p "$AR/wt-x/ai/changes/x1"
arun "$AJ/$(slug "$AR/wt-x")" wx1 apply x1 2026-11-20T14:00:00.000Z
out=$(aus "$APROJ" "$AR/c1" --tsv); code=$?
expect_has "$(printf 'R\twx1:p1\tx1\t/regent:apply\t')"
out=$(aus "$AR/wt-x" "$AR/c2" --tsv); code=$?
expect_has "$(printf 'R\twx1:p1\tx1\t/regent:apply\t')"; expect_has "$(printf 'R\tap1:p1\t7-feat\t')"; expect_has "$(printf 'R\town1:p1\ta1\t')"

name="autopilot: one session id in two directories — one R record, from the newer file"
arun "$OWN" dup1 apply a1 2026-11-21T10:00:00.000Z
arun "$APD" dup1 verify a1 2026-11-21T10:00:00.000Z
touch -t 202611211000 "$OWN/dup1.jsonl"; touch -t 202611211100 "$APD/dup1.jsonl"
out=$(aus "$APROJ" "$AR/c3" --tsv); code=$?
[ "$(printf '%s\n' "$out" | grep -c '^R	dup1:')" = 1 ] && ok || bad "dup1 is not one run"
expect_has "$(printf 'R\tdup1:p1\ta1\t/regent:verify\t')"

name="autopilot: a cache whose stamp is newer than the worktree transcripts — they still appear"
XCC="$AR/xcc"; XAP="$AR/xap"; mkdir -p "$XCC/projects" "$XAP"
arun "$XCC/projects/$(slug "$APROJ")" st1 apply a1 2026-11-22T10:00:00.000Z
xus() { (cd "$APROJ" && CLAUDE_CONFIG_DIR="$XCC" REGENT_AUTOPILOT_HOME="$XAP" "$BASH" "$USAGE" --cache "$AR/c4" --tsv 2>&1); }
out=$(xus); expect_has "$(printf 'R\tst1:p1\t')"
sleep 1
XAPD="$XCC/projects/$(aprefixof "$XAP")8-old"
arun "$XAPD" st2 apply 8-old 2026-11-22T11:00:00.000Z; touch -t 202611221100 "$XAPD/st2.jsonl"
out=$(xus); expect_has "$(printf 'R\tst2:p1\t8-old\t')"; expect_has "$(printf 'R\tst1:p1\t')"
[ -f "$AR/c4/.stamp" ] && ok || bad "the project's own stamp is not .stamp"
[ -f "$AR/c4/.stamps/${XAPD##*/}" ] && ok || bad "no per-directory stamp for the worktree directory"

name="autopilot: the version record of the worktree directory (versions/<directory name>/<session>) is used"
mkdir -p "$HOME/.cache/regent/versions/${APD##*/}"
{ user v1 '<command-name>/regent:apply</command-name>\\n<command-args>7-feat</command-args>' 2026-11-16T10:00:00.000Z
  skill v1 /Users/x/_Private/regent/skills/apply 2026-11-16T10:00:00.100Z
  asst msg_vv1 claude-opus-5-5 2026-11-16T10:01:00.000Z high 10 0 0 0 1; } > "$APD/ver1.jsonl"
printf '%s\t1.8.0\n' "$E0940" > "$HOME/.cache/regent/versions/${APD##*/}/ver1"
out=$(aus "$APROJ" "$AR/c5" --tsv); code=$?
expect_has "$(printf 'R\tver1:v1\t7-feat\t/regent:apply\t1.8.0\tver1\t')"

name="autopilot: REGENT_TRANSCRIPTS is an exact override — the worktree directories are ignored"
out=$(cd "$APROJ" && CLAUDE_CONFIG_DIR="$ACC" REGENT_AUTOPILOT_HOME="$AAP" REGENT_TRANSCRIPTS="$OWN" "$BASH" "$USAGE" --cache "$AR/c6" --tsv 2>&1); code=$?
expect_has "$(printf 'R\town1:p1\t')"; expect_not 'ap1:'; expect_not 'wx1:'

name="autopilot: incremental parse over several directories = parse from the start"
AX="$AR/inc"; AINC="$AR/c-inc"; AFULL="$AR/c-full"
OWN2="$AX/cc/projects/$(slug "$APROJ")"; AP2="$AX/cc/projects/$(aprefixof "$AX/ap")3-a"
atsv() { (cd "$APROJ" && CLAUDE_CONFIG_DIR="$AX/cc" REGENT_AUTOPILOT_HOME="$AX/ap" "$BASH" "$USAGE" --cache "$1" --tsv 2>&1); }
asame() {
  inc=$(atsv "$AINC"); rm -rf "$AFULL"; full=$(atsv "$AFULL"); out=$(printf 'incremental:\n%s\nfrom the start:\n%s' "$inc" "$full")
  [ "$inc" = "$full" ] && ok || bad "$1: incremental differs from a parse from the start"
  for f in "$AFULL"/*.tsv; do cmp -s "$f" "$AINC/${f##*/}" || { bad "$1: ${f##*/} differs from a parse from the start"; return; }; done
  ok
}
arun "$OWN2" i1 apply a1 2026-11-23T10:00:00.000Z; arun "$AP2" i2 apply 3-a 2026-11-23T10:30:00.000Z
# the first files are older than the first parse by whole seconds: `ls -t` of busybox has no finer order
touch -t 202611231000 "$OWN2/i1.jsonl" "$AP2/i2.jsonl"
asame "first parse"
asst msg_i1b claude-opus-5-5 2026-11-23T10:05:00.000Z high 20 0 0 0 7 >> "$AP2/i2.jsonl"
arun "$AP2" i3 verify 3-a 2026-11-23T11:00:00.000Z; arun "$OWN2" i4 verify a1 2026-11-23T11:30:00.000Z
asame "appended and new sessions in both directories"
asame "nothing appended"

echo "usage tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
