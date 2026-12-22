#!/usr/bin/env bash
# Tests for scripts/hooks/session-context.sh — always/sdd/autopilot scope, session and subagent format,
# subagents outside regent: skipped, JSON escaping; plus the real hooks/hooks.json per event and project.
# SIZES=1 prints the bytes each hooks.json case emits.
# Usage: bash scripts/tests/session-context.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HOOK="$(cd "$(dirname "$0")" && pwd)/../hooks/session-context.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/session-context.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/plugin/context" "$T/sdd/ai/docs" "$T/plain"
# the last line is a non-ASCII UTF-8 sample (Polish pangram) — test data for JSON escaping
printf 'Role "partner"\n\twith a tab and \\ a backslash\nzażółć gęślą jaźń\n' > "$T/plugin/context/role.md"
printf 'SDD rules\n' > "$T/plugin/context/sdd.md"
printf 'Template: ${CLAUDE_PLUGIN_ROOT}/templates/x.template\n' > "$T/plugin/context/paths.md"
pass=0
fail=0

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/    /'; }
# run <project> <arguments…> — stdin: $IN (hook JSON)
run() {
  p=$1; shift
  out=$(printf '%s' "$IN" | CLAUDE_PLUGIN_ROOT="$T/plugin" CLAUDE_PROJECT_DIR="$T/$p" "$BASH" "$HOOK" "$@" 2>&1)
  code=$?
}
expect_code()  { if [ "$code" -eq "$1" ]; then ok; else ko "code $code, expected $1"; fi; }
expect_has()   { if printf '%s' "$out" | grep -qF -- "$1"; then ok; else ko "missing: $1"; fi; }
expect_empty() { if [ -z "$out" ]; then ok; else ko "expected empty output"; fi; }
# expect_json <file> — output is valid JSON and the decoded additionalContext = file content
expect_json() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP [$name] no python3 — JSON decoding skipped"; return; }
  if printf '%s' "$out" | python3 -c '
import json, sys
d = json.load(sys.stdin)["hookSpecificOutput"]
assert d["hookEventName"] == "SubagentStart"
assert d["additionalContext"] == open(sys.argv[1], encoding="utf-8").read().rstrip("\n")
' "$1" 2>/dev/null; then ok; else ko "invalid JSON or content differs from $1"; fi
}

SESSION='{"hook_event_name":"SessionStart","source":"startup"}'
sub() { printf '{"hook_event_name":"SubagentStart","agent_id":"a1","agent_type":"%s"}' "$1"; }

name="session always: file content in every project"
IN=$SESSION; run plain session always role.md; expect_code 0; expect_has 'Role "partner"'; expect_has 'zażółć gęślą jaźń'

name="session sdd: project without ai/docs — nothing"
IN=$SESSION; run plain session sdd sdd.md; expect_code 0; expect_empty

name="session sdd: SDD project — content"
IN=$SESSION; run sdd session sdd sdd.md; expect_code 0; expect_has 'SDD rules'

name="subagent always: JSON with escaped quote, tab, backslash and UTF-8"
IN=$(sub regent:architect); run plain subagent always role.md; expect_code 0
expect_has '"hookEventName":"SubagentStart"'; expect_has 'Role \"partner\"\n\twith a tab and \\ a backslash'
expect_json "$T/plugin/context/role.md"

name="\${CLAUDE_PLUGIN_ROOT} expanded to the plugin root — session and subagent"
IN=$SESSION; run plain session always paths.md; expect_has "Template: $T/plugin/templates/x.template"
IN=$(sub regent:architect); run plain subagent always paths.md; expect_has "Template: $T/plugin/templates/x.template"
if printf '%s' "$out" | grep -qF -- '${CLAUDE_PLUGIN_ROOT}'; then ko "literal variable left"; else ok; fi

name="subagent sdd: SDD project — JSON"
IN=$(sub regent:spec-writer); run sdd subagent sdd sdd.md; expect_code 0; expect_json "$T/plugin/context/sdd.md"

name="subagent sdd: project without ai/docs — nothing"
IN=$(sub regent:spec-writer); run plain subagent sdd sdd.md; expect_code 0; expect_empty

name="subagent Explore and Plan — skipped like CLAUDE.md"
IN=$(sub Explore); run sdd subagent always role.md; expect_code 0; expect_empty
IN=$(sub Plan); run sdd subagent always role.md; expect_code 0; expect_empty

name="subagent outside the regent: namespace — nothing (general-purpose, custom agents)"
IN=$(sub general-purpose); run sdd subagent sdd sdd.md; expect_code 0; expect_empty
IN=$(sub my-reviewer); run sdd subagent always role.md; expect_code 0; expect_empty
IN=$(sub other-plugin:reviewer); run sdd subagent sdd sdd.md; expect_code 0; expect_empty

# Scope autopilot: session only, SDD project only, REGENT_AUTOPILOT=1 only; the parameters line validated.
printf 'Unattended rules\n' > "$T/plugin/context/autopilot.md"
PARAMS='^Autopilot parameters: autonomy='
params_count() { n=$(printf '%s\n' "$out" | grep -c -- "$PARAMS"); [ "$n" -eq "$1" ] && ok || ko "parameters line $n times, expected $1"; }
name="autopilot: REGENT_AUTOPILOT=1 in an SDD project — rules and the parameters line"
IN=$SESSION; REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_AUTONOMY=mr REGENT_AUTOPILOT_MAX_SIZE=M run sdd session autopilot autopilot.md
expect_code 0; expect_has 'Unattended rules'; expect_has 'Autopilot parameters: autonomy=mr max_size=M'; params_count 1
name="autopilot: no REGENT_AUTOPILOT — nothing"
IN=$SESSION; REGENT_AUTOPILOT_AUTONOMY=mr run sdd session autopilot autopilot.md; expect_code 0; expect_empty
name="autopilot: REGENT_AUTOPILOT=0 or yes — nothing"
IN=$SESSION; REGENT_AUTOPILOT=0 run sdd session autopilot autopilot.md; expect_empty
IN=$SESSION; REGENT_AUTOPILOT=yes run sdd session autopilot autopilot.md; expect_empty
name="autopilot: REGENT_AUTOPILOT=1 outside an SDD project — nothing"
IN=$SESSION; REGENT_AUTOPILOT=1 run plain session autopilot autopilot.md; expect_code 0; expect_empty
name="subagent.md for a regent: subagent, unattended: the one-command rule; not interactive, not in the main session"
cp "$(dirname "$HOOK")/../../context/subagent.md" "$T/plugin/context/subagent.md"
IN=$(sub regent:qa-engineer)
REGENT_AUTOPILOT=1 run sdd subagent sdd subagent.md; expect_code 0; expect_has "Unattended session: only listed commands are allowed"; expect_has "one simple command per Bash call"
run sdd subagent sdd subagent.md; case "$out" in *"Unattended session:"*) bad "interactive subagent got the unattended line" ;; *) ok ;; esac
REGENT_AUTOPILOT=1 run sdd session sdd subagent.md; case "$out" in *"Unattended session:"*) bad "main session got the subagent line" ;; *) ok ;; esac

name="autopilot: subagent event — nothing on stdout, a usage message"
IN=$(sub regent:backend-dev)
out=$(printf '%s' "$IN" | REGENT_AUTOPILOT=1 CLAUDE_PLUGIN_ROOT="$T/plugin" CLAUDE_PROJECT_DIR="$T/sdd" "$BASH" "$HOOK" subagent autopilot autopilot.md 2>/dev/null)
code=$?; expect_code 0; expect_empty
REGENT_AUTOPILOT=1 run sdd subagent autopilot autopilot.md; expect_has 'session event only'
name="autopilot: parameters missing or invalid — autonomy=spec max_size=S"
IN=$SESSION; REGENT_AUTOPILOT=1 run sdd session autopilot autopilot.md; expect_has 'Autopilot parameters: autonomy=spec max_size=S'
IN=$SESSION; REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_AUTONOMY='mr; rm' REGENT_AUTOPILOT_MAX_SIZE=XL run sdd session autopilot autopilot.md
expect_has 'Autopilot parameters: autonomy=spec max_size=S'
IN=$SESSION; REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_AUTONOMY=spec REGENT_AUTOPILOT_MAX_SIZE=L run sdd session autopilot autopilot.md
expect_has 'Autopilot parameters: autonomy=spec max_size=L'
name="autopilot: EVAL_REGENT_AUTOPILOT* stand in for unset REGENT_AUTOPILOT* (the eval channel)"
IN=$SESSION; EVAL_REGENT_AUTOPILOT=1 EVAL_REGENT_AUTOPILOT_AUTONOMY=mr EVAL_REGENT_AUTOPILOT_MAX_SIZE=M run sdd session autopilot autopilot.md
expect_has 'Unattended rules'; expect_has 'Autopilot parameters: autonomy=mr max_size=M'
IN=$SESSION; REGENT_AUTOPILOT=0 EVAL_REGENT_AUTOPILOT=1 run sdd session autopilot autopilot.md; expect_empty
IN=$SESSION; REGENT_AUTOPILOT=1 REGENT_AUTOPILOT_AUTONOMY=spec EVAL_REGENT_AUTOPILOT_AUTONOMY=mr run sdd session autopilot autopilot.md
expect_has 'Autopilot parameters: autonomy=spec max_size=S'
name="autopilot: other files keep no parameters line"
IN=$SESSION; REGENT_AUTOPILOT=1 run sdd session sdd sdd.md; params_count 0
name="autopilot: the step rules (scope autopilot, another file) — injected, without a second parameters line"
printf 'Step rules\n' > "$T/plugin/context/autopilot-steps.md"
IN=$SESSION; REGENT_AUTOPILOT=1 run sdd session autopilot autopilot-steps.md; expect_has 'Step rules'; params_count 0
IN=$SESSION; run sdd session autopilot autopilot-steps.md; expect_empty

# The real hooks/hooks.json and context/: every session-context.sh entry of one event, concatenated.
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
# event_in <SessionStart|SubagentStart> <project> <hook JSON> — output of all its session-context.sh hooks
event_in() { p=$2; IN=$3; out=""
  for args in $(awk -v ev="\"$1\"" '$0 ~ ev ":" { on = 1; next } on && /^    "[A-Za-z]+":/ { on = 0 }
      on && /session-context\.sh/ { sub(/.*session-context\.sh\\" /, ""); sub(/".*/, ""); gsub(/ /, ","); print }' "$REPO/hooks/hooks.json"); do
    out="$out$(printf '%s' "$IN" | CLAUDE_PLUGIN_ROOT="$REPO" CLAUDE_PROJECT_DIR="$T/$p" "$BASH" "$HOOK" $(printf '%s' "$args" | tr ',' ' ') 2>&1)"
  done
  [ -n "${SIZES:-}" ] && echo "SIZE [$name] $(printf '%s' "$out" | wc -c | tr -d ' ') B"
}
has_file() { if printf '%s' "$out" | grep -qF -- "$(head -1 "$REPO/context/$1")"; then ok; else ko "missing context/$1"; fi; }
lacks_file() { if printf '%s' "$out" | grep -qF -- "$(head -1 "$REPO/context/$1")"; then ko "unexpected context/$1"; else ok; fi; }

name="hooks.json: non-SDD session — nothing"
event_in SessionStart plain "$SESSION"; expect_empty
name="hooks.json: non-SDD regent: subagent — nothing"
event_in SubagentStart plain "$(sub regent:backend-dev)"; expect_empty
name="hooks.json: SDD session — role, sdd, sdd-map, subagent"
event_in SessionStart sdd "$SESSION"; has_file role.md; has_file sdd.md; has_file sdd-map.md; has_file subagent.md
name="hooks.json: SDD regent:backend-dev — subagent.md only"
event_in SubagentStart sdd "$(sub regent:backend-dev)"; has_file subagent.md; lacks_file role.md; lacks_file sdd.md; lacks_file sdd-map.md
expect_has 'The `make` contract'; expect_has 'A spec is a contract'
name="hooks.json: SDD session without REGENT_AUTOPILOT — no autopilot.md"
event_in SessionStart sdd "$SESSION"; lacks_file autopilot.md; lacks_file autopilot-steps.md; lacks_file autopilot-verify.md; params_count 0
name="hooks.json: SDD session with REGENT_AUTOPILOT=1 — autopilot.md after the sdd files, then the step rules, one parameters line"
REGENT_AUTOPILOT=1; export REGENT_AUTOPILOT
event_in SessionStart sdd "$SESSION"; has_file role.md; has_file subagent.md; has_file autopilot.md; has_file autopilot-steps.md; has_file autopilot-verify.md
params_count 1
if printf '%s' "$out" | awk -v a="$(head -1 "$REPO/context/subagent.md")" -v b="$(head -1 "$REPO/context/autopilot.md")" \
  'index($0, a) { sa = NR } index($0, b) { sb = NR } END { exit !(sa && sb && sa < sb) }'; then ok; else ko "autopilot.md not after subagent.md"; fi
if printf '%s' "$out" | awk -v a="$(head -1 "$REPO/context/autopilot.md")" -v b="$(head -1 "$REPO/context/autopilot-steps.md")" \
  'index($0, a) { sa = NR } index($0, b) { sb = NR } END { exit !(sa && sb && sa < sb) }'; then ok; else ko "autopilot-steps.md not after autopilot.md"; fi
name="hooks.json: REGENT_AUTOPILOT=1, non-SDD session — nothing"
event_in SessionStart plain "$SESSION"; expect_empty
name="hooks.json: REGENT_AUTOPILOT=1, regent: subagent — subagent.md only, no autopilot.md"
event_in SubagentStart sdd "$(sub regent:backend-dev)"; has_file subagent.md; lacks_file autopilot.md; lacks_file autopilot-steps.md; lacks_file autopilot-verify.md
params_count 0
unset REGENT_AUTOPILOT
DRAFT='ai/docs/ holds unaccepted init drafts — run /regent:init to review or discard'
name="hooks.json: SDD session without ai/docs/.draft — no draft line"
event_in SessionStart sdd "$SESSION"; if printf '%s' "$out" | grep -qF -- "$DRAFT"; then ko "unexpected draft line"; else ok; fi
name="hooks.json: SDD session with ai/docs/.draft — the draft line exactly once"
: > "$T/sdd/ai/docs/.draft"; event_in SessionStart sdd "$SESSION"
n=$(printf '%s\n' "$out" | grep -cF -- "$DRAFT"); [ "$n" -eq 1 ] && ok || ko "draft line $n times, expected 1"
name="hooks.json: SDD regent: subagent with ai/docs/.draft — no draft line"
event_in SubagentStart sdd "$(sub regent:backend-dev)"; if printf '%s' "$out" | grep -qF -- "$DRAFT"; then ko "unexpected draft line"; else ok; fi
rm -f "$T/sdd/ai/docs/.draft"
name="hooks.json: SDD general-purpose subagent — nothing"
event_in SubagentStart sdd "$(sub general-purpose)"; expect_empty

# .claude/regent.conf language: one line (with subagent.md) only for a valid code other than en.
LANG_RE='Artifact language: '
lang_count() { n=$(printf '%s\n' "$out" | grep -cF -- "$LANG_RE"); [ "$n" -eq "$1" ] && ok || ko "language line $n times, expected $1"; }
# hook_err <event> <hook JSON> — stderr of the hook for subagent.md (stdout dropped)
hook_err() { err=$(printf '%s' "$2" | CLAUDE_PLUGIN_ROOT="$REPO" CLAUDE_PROJECT_DIR="$T/sdd" "$BASH" "$HOOK" "$1" sdd subagent.md 2>&1 >/dev/null); }
name="language: no .claude/regent.conf — no language line"
event_in SessionStart sdd "$SESSION"; lang_count 0
event_in SubagentStart sdd "$(sub regent:backend-dev)"; lang_count 0
name="language=en — no language line"
mkdir -p "$T/sdd/.claude"; printf '# Regent project settings\nversion=1.0.0\nlanguage=en\n' > "$T/sdd/.claude/regent.conf"
event_in SessionStart sdd "$SESSION"; lang_count 0
event_in SubagentStart sdd "$(sub regent:backend-dev)"; lang_count 0
name="language=pl — exactly one line in the session and in the subagent JSON"
mkdir -p "$T/sdd/.claude"; printf 'version=1.0.0\nlanguage = pl\n' > "$T/sdd/.claude/regent.conf"
event_in SessionStart sdd "$SESSION"; lang_count 1; expect_has 'Artifact language: pl — see the "Language" rule.'
event_in SubagentStart sdd "$(sub regent:backend-dev)"; lang_count 1
expect_has 'Artifact language: pl — see the \"Language\" rule."}}'
out=$(sub regent:spec-writer | CLAUDE_PLUGIN_ROOT="$REPO" CLAUDE_PROJECT_DIR="$T/sdd" "$BASH" "$HOOK" subagent sdd subagent.md 2>&1)
if command -v python3 >/dev/null 2>&1; then
  if printf '%s' "$out" | python3 -c 'import json, sys; c = json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]; assert c.count("Artifact language: pl") == 1' 2>/dev/null
  then ok; else ko "invalid JSON or language line count"; fi
else echo "SKIP [$name] no python3 — JSON decoding skipped"; fi
name="language=pl — not for a general-purpose subagent, not outside an SDD project"
event_in SubagentStart sdd "$(sub general-purpose)"; expect_empty
mkdir -p "$T/plain/ai"; mkdir -p "$T/plain/.claude"; cp "$T/sdd/.claude/regent.conf" "$T/plain/.claude/"; event_in SessionStart plain "$SESSION"; expect_empty
name="language=pt-BR — region code accepted"
mkdir -p "$T/sdd/.claude"; printf 'language=pt-BR\n' > "$T/sdd/.claude/regent.conf"; event_in SessionStart sdd "$SESSION"; expect_has 'Artifact language: pt-BR — '
for bad in 'pl; rm -rf /' 'PL' 'polish' 'pl-br' 'p' 'pl_PL' 'pl-PL-x' '$(id)' 'pl"}}'; do
  name="language invalid ($bad) — no line, one warning on stderr without the value"
  mkdir -p "$T/sdd/.claude"; printf 'language=%s\n' "$bad" > "$T/sdd/.claude/regent.conf"
  event_in SessionStart sdd "$SESSION"; lang_count 0
  event_in SubagentStart sdd "$(sub regent:backend-dev)"; lang_count 0
  for ev in session subagent; do
    [ $ev = session ] && j=$SESSION || j=$(sub regent:backend-dev)
    hook_err $ev "$j"
    if [ "$err" = 'regent: .claude/regent.conf: invalid language value — using en (expected a code like pl or pt-BR)' ]
    then ok; else out=$err; ko "$ev: expected exactly the one warning line on stderr"; fi
  done
done
name="language invalid — one warning per hook call"
mkdir -p "$T/sdd/.claude"; printf 'language=xx yy\n' > "$T/sdd/.claude/regent.conf"
e=$(printf '%s' "$SESSION" | CLAUDE_PLUGIN_ROOT="$REPO" CLAUDE_PROJECT_DIR="$T/sdd" "$BASH" "$HOOK" session sdd subagent.md 2>&1 >/dev/null)
[ "$(printf '%s\n' "$e" | grep -c .)" -eq 1 ] && ok || { out=$e; ko "expected exactly one stderr line"; }
e=$(printf '%s' "$SESSION" | CLAUDE_PLUGIN_ROOT="$REPO" CLAUDE_PROJECT_DIR="$T/sdd" "$BASH" "$HOOK" session sdd role.md 2>&1 >/dev/null)
[ -z "$e" ] && ok || { out=$e; ko "role.md does not read the language — no warning expected"; }
rm -f "$T/sdd/.claude/regent.conf" "$T/plain/.claude/regent.conf"; rm -rf "$T/plain/ai"

# .claude/regent.conf dir: the SDD project is <dir>/docs, and one "SDD directory:" line (with subagent.md) only for a valid
# dir other than ai.
# the generated line starts a line (in the subagent JSON: after a \n); the rules only mention it inside backticks
dir_count() { n=$(printf '%s\n' "$out" | grep -oE '(^|\\n)SDD directory: [^<]' | wc -l | tr -d ' '); [ "$n" -eq "$1" ] && ok || ko "directory line $n times, expected $1"; }
name="dir=docs/sdd — an SDD project by docs/sdd/docs; one directory line in the session and in the subagent JSON"
mkdir -p "$T/moved/docs/sdd/docs"; mkdir -p "$T/moved/.claude"; printf '# Regent project settings\ndir = docs/sdd/\nlanguage=pl\n' > "$T/moved/.claude/regent.conf"
event_in SessionStart moved "$SESSION"; has_file sdd.md; dir_count 1; lang_count 1
expect_has "SDD directory: docs/sdd/ — every ai/ path in Regent's instructions means docs/sdd/"
event_in SubagentStart moved "$(sub regent:backend-dev)"; has_file subagent.md; dir_count 1; lang_count 1
name="dir=docs/sdd — unaccepted init drafts are looked for under docs/sdd/docs"
: > "$T/moved/docs/sdd/docs/.draft"; event_in SessionStart moved "$SESSION"
expect_has 'docs/sdd/docs/ holds unaccepted init drafts'; rm -f "$T/moved/docs/sdd/docs/.draft"
name="dir=docs/sdd without docs/sdd/docs — not an SDD project, even with ai/docs"
mkdir -p "$T/stale/ai/docs"; mkdir -p "$T/stale/.claude"; printf 'dir=docs/sdd\n' > "$T/stale/.claude/regent.conf"
event_in SessionStart stale "$SESSION"; expect_empty
event_in SubagentStart stale "$(sub regent:backend-dev)"; expect_empty
name="no dir, dir=ai — no directory line"
event_in SessionStart sdd "$SESSION"; dir_count 0
mkdir -p "$T/sdd/.claude"; printf 'dir=ai\n' > "$T/sdd/.claude/regent.conf"; event_in SessionStart sdd "$SESSION"; dir_count 0; has_file sdd.md
for bad in '../x' '/etc' 'a/../b' '.git' 'a b' 'x"}}' '$(id)'; do
  name="dir invalid ($bad) — ai is used, no directory line, nothing on stderr"
  mkdir -p "$T/sdd/.claude"; printf 'dir=%s\n' "$bad" > "$T/sdd/.claude/regent.conf"
  event_in SessionStart sdd "$SESSION"; dir_count 0; has_file sdd.md
  hook_err session "$SESSION"; [ -z "$err" ] && ok || { out=$err; ko "unexpected stderr"; }
done
rm -f "$T/sdd/.claude/regent.conf"

name="plugin options sdd_dir / language — the defaults of a project without .claude/regent.conf"
mkdir -p "$T/hidden/.ai/docs"
export CLAUDE_PLUGIN_OPTION_SDD_DIR=.ai CLAUDE_PLUGIN_OPTION_LANGUAGE=pl
event_in SessionStart hidden "$SESSION"; has_file sdd.md; dir_count 1; lang_count 1
expect_has "SDD directory: .ai/ — every ai/ path in Regent's instructions means .ai/"
event_in SubagentStart hidden "$(sub regent:backend-dev)"; dir_count 1; lang_count 1
name="plugin options — the project's .claude/regent.conf wins (dir=ai, language=en: no lines)"
mkdir -p "$T/hidden/ai/docs" "$T/hidden/.claude"; printf 'dir=ai\nlanguage=en\n' > "$T/hidden/.claude/regent.conf"
event_in SessionStart hidden "$SESSION"; has_file sdd.md; dir_count 0; lang_count 0
unset CLAUDE_PLUGIN_OPTION_SDD_DIR CLAUDE_PLUGIN_OPTION_LANGUAGE

name="wrong usage — code 0 and a message, session not blocked"
IN=$SESSION; run plain session always ../role.md; expect_code 0; expect_has 'usage'
IN=$SESSION; run plain session always missing.md; expect_code 0; expect_has 'missing '
IN=$SESSION; run plain start always role.md; expect_code 0; expect_has 'unknown event'

echo "session-context tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
