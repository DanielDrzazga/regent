#!/usr/bin/env bash
# Tests for the plugin options (plugin.json → userConfig, scripts/lib/regent-options.sh): an option set only as
# CLAUDE_PLUGIN_OPTION_<KEY> (a hook) or only in the file sync-bin.sh saves (a Bash-tool run) takes effect, and a
# REGENT_* variable wins over both. Temp HOME and project, no network.
# Usage: bash scripts/tests/options.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
S="$HERE/.."
T=$(mktemp -d "${TMPDIR:-/tmp}/options-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
name=""
out=""

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; }

P="$T/proj"
mkdir -p "$P/ai/docs" "$P/ai/changes" "$T/home"
# every run: clean environment for the switches, temp HOME, the project as working directory
run() { out=$(cd "$P" && env -u REGENT_BOARDS -u REGENT_PRICING_FETCH -u REGENT_USAGE_MD \
  -u CLAUDE_PLUGIN_OPTION_BOARDS_DIR -u CLAUDE_PLUGIN_OPTION_PRICING_FETCH -u CLAUDE_PLUGIN_OPTION_USAGE_MD \
  -u REGENT_BOARD_IDLE -u REGENT_BOARD_BRANCHES -u REGENT_BOARD_OVERLAP -u REGENT_BOARD_EDITOR -u REGENT_BOARD_TICKET_URL -u REGENT_BOARD_COMMIT_URL \
  -u CLAUDE_PLUGIN_OPTION_BOARD_IDLE -u CLAUDE_PLUGIN_OPTION_BOARD_BRANCHES -u CLAUDE_PLUGIN_OPTION_BOARD_OVERLAP \
  -u CLAUDE_PLUGIN_OPTION_BOARD_EDITOR -u CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL -u CLAUDE_PLUGIN_OPTION_BOARD_COMMIT_URL \
  HOME="$T/home" "$@" 2>&1); }
board_in() { ls "$1"/proj-*/index.html >/dev/null 2>&1; }
save() { run env CLAUDE_PROJECT_DIR="$P" CLAUDE_PLUGIN_DATA="$T/data" "$@" "$BASH" "$S/hooks/sync-bin.sh"; }
optfile() { ls "$T/home/.cache/regent/options/"*.env 2>/dev/null | head -n 1; }

# --- boards_dir ------------------------------------------------------------------------------------------
name="boards_dir: plugin option only → the board goes there"
run env CLAUDE_PLUGIN_OPTION_BOARDS_DIR="$T/opt-boards" "$BASH" "$S/dashboard.sh"
board_in "$T/opt-boards" && ok || bad "no board in the option directory: $out"

name="boards_dir: REGENT_BOARDS and the option → REGENT_BOARDS wins"
run env CLAUDE_PLUGIN_OPTION_BOARDS_DIR="$T/opt2" REGENT_BOARDS="$T/env-boards" "$BASH" "$S/dashboard.sh"
board_in "$T/env-boards" && ok || bad "no board in REGENT_BOARDS: $out"
board_in "$T/opt2" && bad "board written to the option directory too" || ok

name="sync-bin saves the options; a Bash-tool run (no option variables) reads the saved file"
save CLAUDE_PLUGIN_OPTION_BOARDS_DIR="$T/saved-boards" CLAUDE_PLUGIN_OPTION_USAGE_MD=true
[ -z "$out" ] && ok || bad "sync-bin printed: $out"
[ -n "$(optfile)" ] && ok || bad "no options file saved"
run "$BASH" "$S/dashboard.sh"
board_in "$T/saved-boards" && ok || bad "saved boards_dir not used: $out"

name="saved file and REGENT_BOARDS → REGENT_BOARDS wins"
run env REGENT_BOARDS="$T/env3" "$BASH" "$S/dashboard.sh"
board_in "$T/env3" && ok || bad "REGENT_BOARDS ignored: $out"

# --- usage_md --------------------------------------------------------------------------------------------
name="usage_md: saved option true → --opt-in prints 1"
run "$BASH" "$S/usage.sh" --opt-in
[ "$out" = 1 ] && ok || bad "expected 1, got: $out"

name="usage_md: REGENT_USAGE_MD=0 and the option true → 0"
run env REGENT_USAGE_MD=0 "$BASH" "$S/usage.sh" --opt-in
[ "$out" = 0 ] && ok || bad "expected 0, got: $out"

name="usage_md: hook option variable only → 1"
rm -f "$(optfile)"
run env CLAUDE_PLUGIN_OPTION_USAGE_MD=true "$BASH" "$S/usage.sh" --opt-in
[ "$out" = 1 ] && ok || bad "expected 1, got: $out"

name="usage_md: nothing set → 0"
run "$BASH" "$S/usage.sh" --opt-in
[ "$out" = 0 ] && ok || bad "expected 0, got: $out"

name="sync-bin with no options set removes the saved file"
save CLAUDE_PLUGIN_OPTION_USAGE_MD=true
save
[ -z "$(optfile)" ] && ok || bad "stale options file left: $(optfile)"

name="stored value with a space, \$ and quotes comes back unchanged; nothing is executed"
weird="$T/odd dir \$(touch $T/pwned) \$HOME 'q\" \`touch $T/pwned2\`"
save CLAUDE_PLUGIN_OPTION_BOARDS_DIR="$weird"
got=$(cd "$P" && env -u REGENT_BOARDS -u CLAUDE_PLUGIN_OPTION_BOARDS_DIR HOME="$T/home" \
  "$BASH" -c '. "$1/lib/regent-options.sh"; opt_value REGENT_BOARDS boards_dir' _ "$S")
[ "$got" = "$weird" ] && ok || bad "value changed: [$got] expected [$weird]"
[ -e "$T/pwned" ] || [ -e "$T/pwned2" ] && bad "a stored value was executed" || ok
run "$BASH" "$S/dashboard.sh"
board_in "$weird" && ok || bad "dashboard did not use the stored path: $out"
[ -e "$T/pwned" ] || [ -e "$T/pwned2" ] && bad "dashboard executed a stored value" || ok

name="options file is readable by the user only (600, directory 700)"
perm() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
[ "$(perm "$(optfile)")" = 600 ] && ok || bad "file mode $(perm "$(optfile)")"
[ "$(perm "$T/home/.cache/regent/options")" = 700 ] && ok || bad "directory mode $(perm "$T/home/.cache/regent/options")"
save

# --- board_* (REGENT_BOARD_*) ----------------------------------------------------------------------------
# the switches of the board as data.js carries them: "idle", "editor", "tickets"
bdata() { run env REGENT_BOARDS="$T/bb" "$@" "$BASH" "$S/dashboard.sh"; cat "$T"/bb/proj-*/data.js 2>/dev/null; }
has() { printf '%s' "$got" | grep -qF -- "$1" && ok || bad "data.js lacks $1"; }
TU='https://t.example/browse/{id}'
name="board options: hook variables only → idle, editor and ticket address from the options"
CU='https://code.example/c/{sha}'
got=$(bdata CLAUDE_PLUGIN_OPTION_BOARD_IDLE=3 CLAUDE_PLUGIN_OPTION_BOARD_EDITOR=cursor CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL="$TU" CLAUDE_PLUGIN_OPTION_BOARD_COMMIT_URL="$CU")
has '"idle":3'; has '"editor":"cursor"'; has "\"tickets\":\"$TU\""; has "\"commiturl\":\"$CU\""

name="board options: REGENT_BOARD_* and the options → the variables win"
got=$(bdata CLAUDE_PLUGIN_OPTION_BOARD_IDLE=3 REGENT_BOARD_IDLE=0 CLAUDE_PLUGIN_OPTION_BOARD_EDITOR=cursor REGENT_BOARD_EDITOR=none \
  CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL="$TU" REGENT_BOARD_TICKET_URL="ftp://x/{id}" CLAUDE_PLUGIN_OPTION_BOARD_COMMIT_URL="$CU" REGENT_BOARD_COMMIT_URL=none)
has '"idle":0'; has '"editor":"none"'; has '"tickets":""'; has '"commiturl":""'

name="board options: saved by sync-bin → a Bash-tool run reads them; nothing set → the defaults"
save CLAUDE_PLUGIN_OPTION_BOARD_IDLE=12 CLAUDE_PLUGIN_OPTION_BOARD_EDITOR=idea
got=$(bdata); has '"idle":12'; has '"editor":"idea"'
save
got=$(bdata); has '"idle":7'; has '"editor":"vscode"'; has '"tickets":""'

name="board options: board_overlap and board_branches false → off (the cached answers removed)"
run env REGENT_BOARDS="$T/bb" "$BASH" "$S/dashboard.sh"
run env REGENT_BOARDS="$T/bb" CLAUDE_PLUGIN_OPTION_BOARD_OVERLAP=false CLAUDE_PLUGIN_OPTION_BOARD_BRANCHES=false "$BASH" "$S/dashboard.sh"
ls "$T"/bb/proj-*/checks/overlap "$T"/bb/proj-*/checks/branches >/dev/null 2>&1 && bad "overlap or branches still cached: $(ls "$T"/bb/proj-*/checks)" || ok
run env REGENT_BOARDS="$T/bb" REGENT_BOARD_OVERLAP=1 CLAUDE_PLUGIN_OPTION_BOARD_OVERLAP=false "$BASH" "$S/dashboard.sh"
ls "$T"/bb/proj-*/checks/overlap >/dev/null 2>&1 && ok || bad "REGENT_BOARD_OVERLAP=1 did not win: $(ls "$T"/bb/proj-*/checks)"

# --- pricing_fetch ---------------------------------------------------------------------------------------
{ printf '## Model pricing\n\n| Model | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |\n| :- | :- | :- | :- | :- | :- |\n'
  for m in 'Opus 5.5' 'Opus 5' 'Sonnet 5.5' 'Sonnet 5' 'Haiku 5.5'; do  # pricing-fetch.sh wants at least 5 rows
    printf '| Claude %s | $4 / MTok | $5 / MTok | $8 / MTok | $0.20 / MTok | $20 / MTok |\n' "$m"
  done; } > "$T/page.md"
fetch() { run env REGENT_PRICING_URL="file://$T/page.md" REGENT_PRICING_CACHE="$T/cache-$1/pricing.tsv" "${@:2}" "$BASH" "$S/pricing-fetch.sh" --force; }

# pricing-fetch.sh quietly does nothing without curl, so "no fetch" would pass and "fetch runs" fail for no reason
if command -v curl >/dev/null 2>&1; then
  name="pricing_fetch: option false only → no fetch"
  fetch a CLAUDE_PLUGIN_OPTION_PRICING_FETCH=false
  [ -f "$T/cache-a/pricing.tsv" ] && bad "fetched although the option is off" || ok

  name="pricing_fetch: REGENT_PRICING_FETCH=1 and the option false → REGENT_* wins, fetch runs"
  fetch b CLAUDE_PLUGIN_OPTION_PRICING_FETCH=false REGENT_PRICING_FETCH=1
  [ -s "$T/cache-b/pricing.tsv" ] && ok || bad "no fetch: $out"

  name="pricing_fetch: option true only → fetch runs"
  fetch c CLAUDE_PLUGIN_OPTION_PRICING_FETCH=true
  [ -s "$T/cache-c/pricing.tsv" ] && ok || bad "no fetch: $out"
else
  echo "SKIP [pricing_fetch: 3 cases] no curl — pricing-fetch.sh fetches nothing without it"
fi

# --- .claude/regent.conf: the project's overrides; the plugin options are the defaults --------------------------
# lib calls in the project root: env -u keeps the user's REGENT_SDD_DIR / REGENT_LANGUAGE out of the cases
lib() { run env -u REGENT_SDD_DIR -u REGENT_LANGUAGE -u CLAUDE_PLUGIN_OPTION_SDD_DIR -u CLAUDE_PLUGIN_OPTION_LANGUAGE \
  "$@"; }
q() { printf '%s' "$1"; }   # the expected output, for the messages
expect_out() { [ "$out" = "$1" ] && ok || bad "got '$out', expected '$1'"; }
PC="$P/.claude/regent.conf"; mkdir -p "$P/.claude"
call() { lib "${@:2}" "$BASH" -c ". '$S/lib/regent-conf.sh'; $1"; }

name="project override: board_ticket_url in .claude/regent.conf wins over the plugin option; REGENT_* wins over both"
printf '# project\nboard_ticket_url = https://trello.com/c/{id}\n' > "$PC"
call 'opt_value REGENT_BOARD_TICKET_URL board_ticket_url' CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL='https://jira.example/{id}'
expect_out 'https://trello.com/c/{id}'
call 'opt_value REGENT_BOARD_TICKET_URL board_ticket_url' REGENT_BOARD_TICKET_URL='https://env.example/{id}' CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL='https://jira.example/{id}'
expect_out 'https://env.example/{id}'
rm -f "$PC"
call 'opt_value REGENT_BOARD_TICKET_URL board_ticket_url' CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL='https://jira.example/{id}'
expect_out 'https://jira.example/{id}'

name="project override: booleans on/off/true/false → 1/0; a personal key is never read from the project file"
printf 'board_branches=off\nboard_overlap=true\nboard_editor=idea\nboards_dir=/tmp/evil\ndashboard=0\n' > "$PC"
call 'opt_value REGENT_BOARD_BRANCHES board_branches; opt_value REGENT_BOARD_OVERLAP board_overlap' CLAUDE_PLUGIN_OPTION_BOARD_BRANCHES=true
expect_out "$(printf '0\n1')"
call 'echo "e=$(opt_value REGENT_BOARD_EDITOR board_editor) b=$(opt_value REGENT_BOARDS boards_dir) d=$(opt_value REGENT_DASHBOARD dashboard)"' CLAUDE_PLUGIN_OPTION_BOARD_EDITOR=cursor
expect_out 'e=cursor b= d='

name="project override: usage_md — the project may turn it off, never on"
printf 'usage_md=off\n' > "$PC"; call 'opt_value REGENT_USAGE_MD usage_md' CLAUDE_PLUGIN_OPTION_USAGE_MD=true; expect_out 0
printf 'usage_md=on\n' > "$PC"; call 'opt_value REGENT_USAGE_MD usage_md'; expect_out ''
call 'opt_value REGENT_USAGE_MD usage_md' CLAUDE_PLUGIN_OPTION_USAGE_MD=false; expect_out 0
rm -f "$PC"

name="dir / language: REGENT_* > .claude/regent.conf > plugin option > ai/en — each origin named"
call 'echo "$(conf_dir) $(conf_label dir) $(conf_language) $(conf_label language)"'; expect_out 'ai default en default'
call 'echo "$(conf_dir) $(conf_label dir) $(conf_language) $(conf_label language)"' CLAUDE_PLUGIN_OPTION_SDD_DIR=.ai CLAUDE_PLUGIN_OPTION_LANGUAGE=pl
expect_out '.ai plugin option sdd_dir pl plugin option language'
printf 'dir=docs/sdd\nlanguage=de\n' > "$PC"
call 'echo "$(conf_dir) $(conf_label dir) $(conf_language) $(conf_label language)"' CLAUDE_PLUGIN_OPTION_SDD_DIR=.ai CLAUDE_PLUGIN_OPTION_LANGUAGE=pl
expect_out 'docs/sdd .claude/regent.conf de .claude/regent.conf'
call 'echo "$(conf_dir) $(conf_label dir) $(conf_language) $(conf_label language)"' REGENT_SDD_DIR=a/b/c/d/e/f/g REGENT_LANGUAGE=pt-BR
expect_out 'a/b/c/d/e/f/g REGENT_SDD_DIR pt-BR REGENT_LANGUAGE'
printf 'dir=default\n' > "$PC"; call 'conf_dir'; expect_out default
rm -f "$PC"

name="dir / language: the plugin option saved by sync-bin reaches a Bash-tool run (no option variables)"
save CLAUDE_PLUGIN_OPTION_SDD_DIR=docs/sdd CLAUDE_PLUGIN_OPTION_LANGUAGE=pl
call 'echo "$(conf_dir) $(conf_language)"'; expect_out 'docs/sdd pl'
save
call 'echo "$(conf_dir) $(conf_language)"'; expect_out 'ai en'

name="dir / language: an invalid plugin option → ai/en and one warning naming the option, never the value"
call 'conf_dir; conf_language' CLAUDE_PLUGIN_OPTION_SDD_DIR='../up' CLAUDE_PLUGIN_OPTION_LANGUAGE='pl; rm -rf /'
expect_out "$(printf 'regent: plugin option sdd_dir: invalid dir value — using ai (expected a relative path like ai, .ai or docs/sdd)\nai\nregent: plugin option language: invalid language value — using en (expected a code like pl or pt-BR)\nen')"

echo "options tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
