#!/usr/bin/env bash
# Tests for the autopilot audit log: scripts/hooks/autopilot-audit.sh (hook JSON on stdin → one JSON line), the
# masking, the 300-character cut, silence outside autopilot, and scripts/autopilot/audit.sh (the summary, the MR
# block, the last Bash commands, `autopilot.sh audit <key>`, the log outside `git status`); the checksum (E16): _sha256
# with each tool (fakes first on PATH by absolute path), the Log line, the .sums record, a stored copy that is not a
# prefix kept, `audit verify` with a checksum and from the MR (a fake curl serves a GitHub mr-body).
# Usage: bash scripts/tests/autopilot-audit.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
HOOK="$HERE/../hooks/autopilot-audit.sh"
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-audit-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
pass=0
fail=0
name=""

command -v jq >/dev/null 2>&1 || { echo "autopilot-audit.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; }
expect_eq() { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
expect_has() { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1 — got: $out"; }
expect_not() { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
TAB=$(printf '\t')

mkdir -p "$T/home"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"

WT="$T/wt"
mkdir -p "$WT/src" "$WT/.autopilot"
git -C "$WT" init -q
printf '.autopilot/\n' >> "$WT/.git/info/exclude"
LOG="$WT/.autopilot/audit.jsonl"

# call <tool> <tool_input JSON> [extra jq fields] [env…]: the hook in the worktree with REGENT_AUTOPILOT=1; HOOK_OUT = stdout
call() {
  local tool=$1 in=$2 extra=${3:-'{}'} json
  shift 3 2>/dev/null || shift $#
  json=$(jq -cn --arg t "$tool" --argjson i "$in" --argjson x "$extra" --arg c "$WT" \
    '{hook_event_name: "PostToolUse", session_id: "s-1", cwd: $c, tool_name: $t, tool_input: $i, tool_response: {}} + $x')
  HOOK_OUT=$(printf '%s' "$json" | (cd "$WT" && env -u CLAUDE_PROJECT_DIR -u REGENT_AUTOPILOT_AUDIT REGENT_AUTOPILOT=1 \
    REGENT_AUTOPILOT_STEP=apply "$@" "$BASH" "$HOOK"))
  HOOK_RC=$?
}
last() { tail -n 1 "$LOG" | jq -r "$1"; }
mask() { printf '%s' "$1" | (. "$HERE/../autopilot/audit.sh"; audit_mask); }

# ================================================================== the hook
name="one line per call with the right fields; nothing on stdout; exit 0"
call Bash '{"command":"make test"}'
expect_eq "$HOOK_RC" 0
expect_eq "$HOOK_OUT" ""
expect_eq "$(wc -l < "$LOG" | tr -d ' ')" 1
expect_eq "$(last '[.step, .session_id, .agent, .tool, .input, .ok] | join("|")')" "apply|s-1|main|Bash|make test|true"
last '.ts' | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' && ok || bad "ts: $(last .ts)"
expect_eq "$(last 'keys | join(",")')" "agent,input,ok,session_id,step,tool,ts"

name="file tools: the path relative to the worktree; Task/Agent: the subagent type; a subagent's call: its agent type"
call Write "{\"file_path\":\"$WT/src/a.ts\",\"content\":\"secret stuff\"}"
expect_eq "$(last .input)" "src/a.ts"
call NotebookEdit "{\"notebook_path\":\"$WT/nb.ipynb\"}"
expect_eq "$(last .input)" "nb.ipynb"
call Read '{"file_path":"/etc/hosts"}'
expect_eq "$(last .input)" "/etc/hosts"
call Task '{"subagent_type":"regent:backend-dev","prompt":"do it"}'
expect_eq "$(last '.tool + " " + .input')" "Task regent:backend-dev"
call Agent '{"prompt":"x"}'
expect_eq "$(last .input)" "general-purpose"
call Grep '{"pattern":"TODO","path":"src"}' '{"agent_type":"regent:qa-engineer","agent_id":"a1"}'
expect_eq "$(last '.agent + " " + .input')" "regent:qa-engineer TODO"

name="a failed call (PostToolUseFailure) is recorded with ok false"
call Bash '{"command":"npm test"}' '{"hook_event_name":"PostToolUseFailure","error":"exit 1"}'
expect_eq "$(last '.input + " " + (.ok | tostring)')" "npm test false"

name="masking: TOKEN=…, an Authorization header, ?token= in a URL"
call Bash '{"command":"TOKEN=abc123def456 make deploy"}'
expect_eq "$(last .input)" "TOKEN=*** make deploy"
call Bash '{"command":"curl -H \"Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig\" https://api.example.com/x"}'
expect_eq "$(last .input)" 'curl -H "Authorization: Bearer ***" https://api.example.com/x'
call Bash '{"command":"curl https://h.example.com/api?token=s3cr3t&page=2"}'
expect_eq "$(last .input)" "curl https://h.example.com/api?token=***&page=2"
last .input | grep -q 's3cr3t' && bad "the token stayed in the log" || ok
grep -q 'abc123def456\|eyJhbGci\|s3cr3t' "$LOG" && bad "a secret reached the log file" || ok

name="mask: more shapes, and what stays"
expect_eq "$(mask 'export GITHUB_TOKEN="ghp_abcdefghijklmnopqrstuvwxyz0123"')" 'export GITHUB_TOKEN=***'
expect_eq "$(mask 'curl -H "PRIVATE-TOKEN: glpat-abcdefghij1234567890" x')" 'curl -H "PRIVATE-TOKEN: ***" x'
expect_eq "$(mask 'git remote add o https://x:ghp_abcdefghijklmnopqrstuvwxyz0123@github.com/a/b')" 'git remote add o https://x:ghp_***@github.com/a/b'
expect_eq "$(mask 'password=hunter2 DB_PASSWD=x api_key: AKIA')" 'password=*** DB_PASSWD=*** api_key: ***'
expect_eq "$(mask 'sig=0123456789abcdef0123456789abcdef')" 'sig=***'
expect_eq "$(mask 'echo sk-ant-api03-abcdefghijklmnopqrstu')" 'echo sk-***'
expect_eq "$(mask 'authorization: token deadbeef')" 'authorization: token ***'
expect_eq "$(mask 'git log --format=%H -n 3 src/components/task-list-item-renderer.ts')" 'git log --format=%H -n 3 src/components/task-list-item-renderer.ts'
expect_eq "$(mask 'npm run build -- --mode=production https://registry.npmjs.org/x')" 'npm run build -- --mode=production https://registry.npmjs.org/x'

name="a 5,000-character command is cut to 300"
long=$(awk 'BEGIN { for (i = 0; i < 5000; i++) printf "x" }')
call Bash "{\"command\":\"echo $long\"}"
expect_eq "$(last '.input | length')" 300
expect_eq "$(last '.input[0:5]')" "echo "

name="silent outside autopilot: no REGENT_AUTOPILOT, no line, no stdout"
n=$(wc -l < "$LOG" | tr -d ' ')
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"ls"},"cwd":"%s"}' "$WT" | (cd "$WT" && env -u REGENT_AUTOPILOT "$BASH" "$HOOK"))
expect_eq "$?|$out" "0|"
expect_eq "$(wc -l < "$LOG" | tr -d ' ')" "$n"

name="REGENT_AUTOPILOT_AUDIT names the log; without it and without .autopilot/ nothing is written"
call Bash '{"command":"ls"}' '{}' REGENT_AUTOPILOT_AUDIT="$T/other.jsonl"
expect_eq "$(jq -r .input "$T/other.jsonl")" "ls"
mkdir -p "$T/plain"
printf '{"tool_name":"Bash","tool_input":{"command":"ls"},"cwd":"%s"}' "$T/plain" | (cd "$T/plain" && env -u CLAUDE_PROJECT_DIR -u REGENT_AUTOPILOT_AUDIT REGENT_AUTOPILOT=1 "$BASH" "$HOOK")
expect_eq "$(ls -A "$T/plain")" ""

name="a broken input: exit 0, no line"
n=$(wc -l < "$LOG" | tr -d ' ')
printf 'not json' | (cd "$WT" && env -u CLAUDE_PROJECT_DIR REGENT_AUTOPILOT=1 "$BASH" "$HOOK"); expect_eq "$?" 0
expect_eq "$(wc -l < "$LOG" | tr -d ' ')" "$n"

name="the log is not in git status"
expect_eq "$(git -C "$WT" status --porcelain -- .autopilot)" ""

# ================================================================== the summary
name="the summary counts sessions per step, tools, Bash first words, files written"
S="$T/sum.jsonl"
{
  for l in 'propose|p1|Read|ai/docs/a.md' 'propose|p1|Write|ai/changes/c/proposal.md' 'apply|a1|Bash|make test' \
           'apply|a1|Bash|FOO=*** make lint' 'apply|a1|Bash|git status' 'apply|a1|Edit|src/a.ts' 'apply|a1|Edit|src/a.ts' \
           'apply|a2|Bash|make test' 'verify|v1|Task|regent:code-reviewer'; do
    IFS='|' read -r st sid tool in <<EOF
$l
EOF
    jq -cn --arg st "$st" --arg s "$sid" --arg t "$tool" --arg i "$in" '{ts: "2026-11-17T01:00:00Z", step: $st, session_id: $s, agent: "main", tool: $t, input: $i, ok: true}'
  done
  echo '{"ts":"x","step":"apply","session_id":"a2","agent":"main","tool":"Bash","input":"npm te'   # a torn line
  jq -cn '{ts: "x", step: "apply", session_id: "a2", agent: "main", tool: "Bash", input: "npm test", ok: false}'
} > "$S"
sum=$(. "$HERE/../autopilot/audit.sh"; audit_summary "$S")
printf '%s\n' "$sum" | grep -qxF -- '- **Sessions:** 4 (apply 2, propose 1, verify 1) · **tool calls:** 10 (1 failed)' && ok || bad "sessions line: $sum"
printf '%s\n' "$sum" | grep -qxF -- '- **Tool calls per tool:** Bash 5, Edit 2, Read 1, Task 1, Write 1' && ok || bad "tools line: $sum"
printf '%s\n' "$sum" | grep -qxF -- '- **Bash commands (first word):** `make` 3, `git` 1, `npm` 1' && ok || bad "bash line: $sum"
printf '%s\n' "$sum" | grep -qxF -- '- **Files written:** `ai/changes/c/proposal.md`, `src/a.ts`' && ok || bad "files line: $sum"
expect_eq "$(. "$HERE/../autopilot/audit.sh"; audit_summary "$T/none.jsonl")" "No tool calls recorded."

name="the MR block is collapsed; the last Bash commands"
blk=$(. "$HERE/../autopilot/audit.sh"; AP_HOST=hostA audit_block "$S" 42)
expect_eq "$(printf '%s\n' "$blk" | head -n 2 | tr '\n' '|')" "<details>|<summary>What autopilot ran</summary>|"
printf '%s\n' "$blk" | grep -qF 'The full log stays on hostA: `autopilot.sh audit 42`.' && ok || bad "block footer: $blk"
expect_eq "$(printf '%s\n' "$blk" | tail -n 1)" "</details>"
lb=$(. "$HERE/../autopilot/audit.sh"; audit_last_bash "$S" 3)
expect_eq "$(printf '%s\n' "$lb" | sed -n '4,6p' | tr '\n' '|')" "git status|make test|npm test|"
expect_eq "$(. "$HERE/../autopilot/audit.sh"; audit_last_bash "$T/none.jsonl")" ""

# ================================================================== autopilot.sh audit <key>
name="audit <key>: the live log of the worktree, else the stored copy, else exit 1"
P="$T/proj"; H="$T/aphome"
mkdir -p "$P"
PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
mkdir -p "$PD/wt/7-add-ping/.autopilot"; : > "$PD/wt/7-add-ping/.git"
cp "$S" "$PD/wt/7-add-ping/.autopilot/audit.jsonl"
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" "$AP" audit 7); rc=$?
expect_eq "$rc" 0
printf '%s\n' "$out" | head -n 1 | grep -qF "audit log: $PD/wt/7-add-ping/.autopilot/audit.jsonl" && ok || bad "live: $out"
printf '%s\n' "$out" | grep -qF '**tool calls:** 10' && ok || bad "live summary: $out"
# the stored copy (audit_store from the worktree), then the worktree goes
(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" -c ". '$AP'; WT='$PD/wt/7-add-ping'; audit_store 7")
[ -f "$H/audit/$(basename "$PD")/7.jsonl" ] && ok || bad "stored copy missing"
rm -rf "$PD/wt/7-add-ping"
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" "$AP" audit 7); rc=$?
expect_eq "$rc" 0
printf '%s\n' "$out" | head -n 1 | grep -qF "audit log: $H/audit/$(basename "$PD")/7.jsonl" && ok || bad "stored: $out"
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" "$AP" audit 8); rc=$?
expect_eq "$rc" 1
printf '%s\n' "$out" | grep -qF "no audit log for issue 8" && ok || bad "none: $out"
(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" "$AP" audit >/dev/null); expect_eq "$?" 2

# ================================================================== the checksum (E16)
# a real hash for the fakes, by absolute path
REAL=""
if c=$(command -v sha256sum) && [ "$(printf '' | "$c" | cut -d' ' -f1)" = e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 ]; then REAL="$c"
elif c=$(command -v shasum); then REAL="$c -a 256"
elif c=$(command -v openssl); then REAL="$c dgst -sha256 -r"; fi
if [ -z "$REAL" ]; then echo "autopilot-audit.test.sh: no sha256 tool on this machine — the checksum tests skipped"
else
real_sha() { $REAL "${1:--}" 2>/dev/null | cut -d' ' -f1; }
SHA_LOG="$T/sha.log"
# fakebin <dir> <tool:ok|broken>…: a working fake logs `<tool> <args>` and hashes with the real tool; a broken one exits 1
fakebin() {
  local d=$1 t m; shift; mkdir -p "$d"
  for t in "$@"; do
    m=${t#*:}; t=${t%%:*}
    if [ "$m" = ok ]; then
      printf '#!/bin/bash\necho "%s $*" >> "$FAKE_SHA_LOG"\nf=${!#}; case "$f" in -?*|%s) f=- ;; esac\nh=$(%s "$f" | cut -d" " -f1)\nprintf "%%s  %%s\\n" "$h" "$f"\n' \
        "$t" "$t" "$REAL" > "$d/$t"
    else
      printf '#!/bin/bash\necho "%s broken" >> "$FAKE_SHA_LOG"\nexit 1\n' "$t" > "$d/$t"
    fi
    chmod +x "$d/$t"
  done
}
fakebin "$T/fk1" sha256sum:ok
fakebin "$T/fk2" sha256sum:broken shasum:ok
fakebin "$T/fk3" sha256sum:broken shasum:broken openssl:ok
fakebin "$T/fk0" sha256sum:broken shasum:broken openssl:broken
printf 'hello audit\n' > "$T/h.txt"
H_SHA=$(real_sha "$T/h.txt")
# sha <fake dir> <code>: audit.sh sourced with the fakes first on PATH
sha() { : > "$SHA_LOG"; out=$(PATH="$1:$PATH" FAKE_SHA_LOG="$SHA_LOG" "$BASH" -c '. "$1"; eval "$2"' _ "$HERE/../autopilot/audit.sh" "$2" 2>&1); }

name="_sha256: the first tool that works — sha256sum, else shasum -a 256, else openssl dgst -sha256 -r; a file or stdin"
sha "$T/fk1" '_sha256_tool; _sha256 '"'$T/h.txt'"'; _sha256 - < '"'$T/h.txt'"
expect_eq "$out" "$(printf 'sha256sum\n%s\n%s' "$H_SHA" "$H_SHA")"
grep -q "^sha256sum $T/h.txt\$" "$SHA_LOG" && ok || bad "sha256sum not called with the file: $(cat "$SHA_LOG")"
sha "$T/fk2" '_sha256_tool; _sha256 '"'$T/h.txt'"
expect_eq "$out" "$(printf 'shasum\n%s' "$H_SHA")"
grep -q "^shasum -a 256 $T/h.txt\$" "$SHA_LOG" && ok || bad "shasum -a 256 not called: $(cat "$SHA_LOG")"
sha "$T/fk3" '_sha256_tool; _sha256 - < '"'$T/h.txt'"
expect_eq "$out" "$(printf 'openssl\n%s' "$H_SHA")"
grep -q "^openssl dgst -sha256 -r\$" "$SHA_LOG" && ok || bad "openssl dgst -sha256 -r not called: $(cat "$SHA_LOG")"
sha "$T/fk0" '_sha256_tool; echo "rc=$?"; _sha256 '"'$T/h.txt'"'; echo "rc=$?"'
expect_eq "$out" "$(printf 'rc=1\nrc=1')"

# a project with a GitHub tracker; a fake curl serves pulls?state=all from $FAKE_PRS
P2="$T/proj2"; H2="$T/aphome2"; NOW=1794830400
mkdir -p "$P2/ai" "$T/cbin"
printf '%s\n' "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" > "$P2/ai/autopilot.conf"
cat > "$T/cbin/curl" <<'EOF'
#!/bin/bash
out=/dev/stdout; w=""
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift ;; -w) w=$2; shift ;; esac; shift; done
url=$(sed -n 's/^url = "\(.*\)"$/\1/p')
echo "CALL $url" >> "$FAKE_CURL_LOG"
case "$url" in
  "https://api.github.com/repos/acme/app/pulls?state=all&head=acme%3Aregent%2F7-add-ping&per_page=100") cat "$FAKE_PRS" > "$out" ;;
  *) echo '[]' > "$out" ;;
esac
[ -n "$w" ] && printf 200
exit 0
EOF
chmod +x "$T/cbin/curl"
PD2="$H2/proj2-$(cd "$P2" && pwd | cksum | cut -d' ' -f1)"
WT2="$PD2/wt/7-add-ping"
mkdir -p "$WT2/.autopilot"
ST="$H2/audit/$(basename "$PD2")/7.jsonl"; SUMS="$H2/audit/$(basename "$PD2")/7.sums"
ap() {
  out=$(cd "$P2" && env PATH="$T/cbin:$PATH" REGENT_AUTOPILOT_HOME="$H2" REGENT_AUTOPILOT_NOW="${AT:-$NOW}" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_TRACKER_TOKEN=tok FAKE_PRS="$T/prs.json" FAKE_CURL_LOG="$T/curl2.log" \
    "$BASH" "$AP" "$@" 2>&1)
  code=$?
}
# deliver <description file> <mode>: select.sh _audit_mr in the worktree, as a delivery calls it
deliver() {
  out=$(cd "$P2" && env REGENT_AUTOPILOT_HOME="$H2" REGENT_AUTOPILOT_NOW="${AT:-$NOW}" REGENT_AUTOPILOT_HOST=hostA \
    "$BASH" -c '. "$1"; config_load >/dev/null || exit 9; WT=$2; BRANCH=regent/7-add-ping; printf "Intro\n" > "$3"; _audit_mr 7 "$3" "$4"' \
    _ "$AP" "$WT2" "$1" "$2" 2>&1)
}
# mr <description file> [crlf]: the fake PR list holds one merged and one newer PR of the branch, the newer one with the file as body
mr() {
  jq -n --rawfile b "$1" --arg crlf "${2:-}" '[{number: 3, state: "closed", head: {ref: "regent/7-add-ping"}, body: "old"},
    {number: 9, state: "closed", merged_at: "2026-11-17T10:00:00Z", head: {ref: "regent/7-add-ping"},
     body: (if $crlf == "" then $b else ($b | gsub("\n"; "\r\n")) end)}]' > "$T/prs.json"
}

name="the MR block's Log line names the stored copy's sha256, bytes and lines; one .sums line"
head -n 3 "$S" > "$WT2/.autopilot/audit.jsonl"
deliver "$T/d1.md" ready
expect_eq "$out" ""
SHA1=$(real_sha "$ST"); B1=$(wc -c < "$ST" | tr -d ' ')
grep -qxF "Log: sha256 \`$SHA1\` over $B1 bytes (3 lines) · check it on hostA: \`autopilot.sh audit verify 7\`" "$T/d1.md" && ok || bad "Log line: $(cat "$T/d1.md")"
expect_eq "$(sed -n '/The full log stays/,$p' "$T/d1.md" | tr '\n' '|')" "The full log stays on hostA: \`autopilot.sh audit 7\`.||Log: sha256 \`$SHA1\` over $B1 bytes (3 lines) · check it on hostA: \`autopilot.sh audit verify 7\`||</details>|"
expect_eq "$(cat "$SUMS")" "$NOW${TAB}$SHA1${TAB}$B1${TAB}3${TAB}7.jsonl${TAB}regent/7-add-ping${TAB}ready"

name="two deliveries → two .sums lines; verify of each checksum passes on the grown log (INFO for the first)"
sed -n '4,5p' "$S" >> "$WT2/.autopilot/audit.jsonl"
AT=$((NOW + 60)) deliver "$T/d2.md" ready
SHA2=$(real_sha "$ST"); B2=$(wc -c < "$ST" | tr -d ' ')
expect_eq "$(wc -l < "$SUMS" | tr -d ' ')" 2
expect_eq "$(tail -n 1 "$SUMS" | cut -f2-5)" "$SHA2${TAB}$B2${TAB}5${TAB}7.jsonl"
grep -qF "Log: sha256 \`$SHA2\` over $B2 bytes (5 lines)" "$T/d2.md" && ok || bad "second Log line: $(cat "$T/d2.md")"
ap audit verify 7 "$SHA1"; expect_eq "$code" 0
expect_has "OK sha256 $SHA1 = the first $B1 bytes of $ST (3 lines)"
expect_has "INFO the log has grown by 2 lines since (later steps)"
ap audit verify 7 "$(printf '%s' "$SHA2" | tr 'a-f' 'A-F')"; expect_eq "$code" 0
expect_has "OK sha256 $SHA2 = the first $B2 bytes of $ST (5 lines)"
expect_not "INFO the log has grown"

name="an unknown checksum → MISMATCH, exit 1; a malformed one → exit 2"
ap audit verify 7 "$(printf '%064d' 0)"; expect_eq "$code" 1
expect_has "MISMATCH sha256 $(printf '%064d' 0) was not recorded by a delivery on this host"
ap audit verify 7 xyz; expect_eq "$code" 2
ap audit verify; expect_eq "$code" 2

name="verify without a checksum reads mr-body (the newest PR, merged): a matching line and summary → 0"
mr "$T/d2.md"
: > "$T/curl2.log"
ap audit verify 7; expect_eq "$code" 0
expect_has "INFO the MR of branch regent/7-add-ping names sha256 $SHA2"
expect_has "OK sha256 $SHA2 = the first $B2 bytes"
expect_has "OK the MR's summary matches the log"
grep -qF 'CALL https://api.github.com/repos/acme/app/pulls?state=all&head=acme%3Aregent%2F7-add-ping&per_page=100' "$T/curl2.log" && ok || bad "no mr-body call: $(cat "$T/curl2.log")"

name="verify from the MR: a description with CRLF line ends → 0"
mr "$T/d2.md" crlf
grep -q $'\r' "$T/prs.json" || grep -q '\\r' "$T/prs.json" && ok || bad "the fixture has no CR"
ap audit verify 7; expect_eq "$code" 0
expect_has "OK the MR's summary matches the log"

name="verify from the MR: a hand-edited summary → MISMATCH with the differing lines, exit 1"
sed 's/^- \*\*Files written:\*\* .*/- **Files written:** none/' "$T/d2.md" > "$T/d2-edited.md"
mr "$T/d2-edited.md"
ap audit verify 7; expect_eq "$code" 1
expect_has "OK sha256 $SHA2"
expect_has "MISMATCH the MR's summary differs from the log"
expect_has "  MR:  - **Files written:** none"
expect_has "  log: - **Files written:** \`ai/changes/c/proposal.md\`"

name="verify from the MR: a description without the Log line → exit 1"
grep -v '^Log: sha256' "$T/d2.md" > "$T/d2-noline.md"
mr "$T/d2-noline.md"
ap audit verify 7; expect_eq "$code" 1
expect_has "MISMATCH the MR of branch regent/7-add-ping has no \`Log: sha256\` line"
echo '[]' > "$T/prs.json"
ap audit verify 7; expect_eq "$code" 1
expect_has "MISMATCH no MR description of branch regent/7-add-ping"

name="verify on Trello without a checksum → exit 2"
cp "$P2/ai/autopilot.conf" "$T/conf.bak"
printf '%s\n' "tracker = trello" "tracker.project = brd1" > "$P2/ai/autopilot.conf"
ap audit verify 7; expect_eq "$code" 2
expect_has "ERROR Trello has no MR — pass the checksum"
ap audit verify 7 "$SHA2"; expect_eq "$code" 0
name="verify on Jira without a checksum → exit 2 (no MR); with one → the stored log checked"
printf '%s\n' "tracker = jira" "tracker.host = acme.atlassian.net" "tracker.project = PROJ" > "$P2/ai/autopilot.conf"
ap audit verify 7; expect_eq "$code" 2
expect_has "ERROR Jira has no MR — pass the checksum: autopilot.sh audit verify 7 <sha256>"
ap audit verify 7 "$SHA2"; expect_eq "$code" 0
cp "$T/conf.bak" "$P2/ai/autopilot.conf"

name="a byte changed in the stored log → MISMATCH, exit 1"
cp "$ST" "$T/st.bak"
sed '1s/propose/PROPOSE/' "$T/st.bak" > "$ST"
ap audit verify 7 "$SHA1"; expect_eq "$code" 1
expect_has "MISMATCH sha256 $SHA1: the first $B1 bytes of $ST hash differently — the stored log was changed after the delivery"
cp "$T/st.bak" "$ST"

name="a stored copy that is not a prefix of the new live log → kept as 7.<epoch>.jsonl, its .sums lines renamed, verify passes"
tail -n 2 "$S" > "$WT2/.autopilot/audit.jsonl"
AT=$((NOW + 120)) deliver "$T/d3.md" draft
KEPT="${ST%.jsonl}.$((NOW + 120)).jsonl"
expect_has "WARN the stored audit log of 7 is not a prefix of the live log — the old copy kept as $KEPT"
cmp -s "$KEPT" "$T/st.bak" && ok || bad "the kept copy differs from the old stored log"
cmp -s "$ST" "$WT2/.autopilot/audit.jsonl" && ok || bad "the new stored copy is not the live log"
expect_eq "$(cut -f5 "$SUMS" | tr '\n' ' ')" "$(basename "$KEPT") $(basename "$KEPT") 7.jsonl "
expect_eq "$(tail -n 1 "$SUMS" | cut -f7)" draft
ap audit verify 7 "$SHA1"; expect_eq "$code" 0
expect_has "OK sha256 $SHA1 = the first $B1 bytes of $KEPT (3 lines)"
ap audit verify 7 "$(real_sha "$ST")"; expect_eq "$code" 0

name="no sha256 tool: no Log line, a WARN, the log stored as before"
printf '%s\n' "$(head -n 1 "$S")" >> "$WT2/.autopilot/audit.jsonl"
n=$(wc -l < "$SUMS" | tr -d ' ')
out=$(cd "$P2" && env PATH="$T/fk0:$PATH" FAKE_SHA_LOG="$SHA_LOG" REGENT_AUTOPILOT_HOME="$H2" REGENT_AUTOPILOT_NOW="$NOW" \
  "$BASH" -c '. "$1"; config_load >/dev/null || exit 9; WT=$2; BRANCH=regent/7-add-ping; : > "$3"; _audit_mr 7 "$3" ready' \
  _ "$AP" "$WT2" "$T/d4.md" 2>&1)
expect_has "WARN no sha256 tool (sha256sum, shasum, openssl) — the MR gets no audit checksum"
grep -q '^Log: sha256' "$T/d4.md" && bad "a Log line without a tool" || ok
grep -qx '<summary>What autopilot ran</summary>' "$T/d4.md" && ok || bad "no block without a tool"
expect_eq "$(wc -l < "$SUMS" | tr -d ' ')" "$n"
cmp -s "$ST" "$WT2/.autopilot/audit.jsonl" && ok || bad "the log not stored without a tool"
fi

echo "autopilot-audit.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
