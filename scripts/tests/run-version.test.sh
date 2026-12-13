#!/usr/bin/env bash
# Tests for scripts/hooks/run-version.sh — one record per session start in ~/.cache/regent/versions/<project>/,
# in every project, silence on stdout and stderr, nothing on bad input, the 30-day pruning once a day.
# Usage: bash scripts/tests/run-version.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
HOOK="$HERE/../hooks/run-version.sh"
HOOKS_JSON="$HERE/../../hooks/hooks.json"
T=$(mktemp -d "${TMPDIR:-/tmp}/run-version.XXXXXX")
trap 'rm -rf "$T"' EXIT
H="$T/home"
P="$T/my project.x"
mkdir -p "$H" "$P" "$T/plugin/.claude-plugin"
printf '{\n  "name": "regent",\n  "version": "1.7.0",\n  "description": "x"\n}\n' > "$T/plugin/.claude-plugin/plugin.json"
KEY=$(cd "$P" && pwd | sed 's/[^A-Za-z0-9]/-/g')
V="$H/.cache/regent/versions"
pass=0
fail=0
name=""

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); echo "FAIL [$name] $1"; }
json() { printf '{"session_id":"%s","transcript_path":"/x/%s.jsonl","cwd":"/x","hook_event_name":"SessionStart","source":"startup"}' "$1" "$1"; }
# run <stdin> [shell] — the hook in project P, HOME=H; stdout to $out, stderr to $err
run() {
  out=$(printf '%s' "$1" | HOME="$H" CLAUDE_PLUGIN_ROOT="$T/plugin" CLAUDE_PROJECT_DIR="$P" "${2:-$BASH}" "$HOOK" 2>"$T/err"); code=$?
  err=$(cat "$T/err")
}
silent() {
  if [ "$code" -eq 0 ]; then ok; else ko "exit code $code"; fi
  if [ -z "$out" ]; then ok; else ko "stdout not empty: $out"; fi
  if [ -z "$err" ]; then ok; else ko "stderr not empty: $err"; fi
}
nothing() { if [ -e "$V" ] && [ -n "$(find "$V" -type f ! -name .pruned)" ]; then ko "a record was written: $(find "$V" -type f)"; else ok; fi; }
rec_re='^[0-9][0-9]*	1\.7\.0$'

name="first start: one record, stdout and stderr empty, exit 0"
run "$(json 0a1b2c3d-1111-2222-3333-444455556666)"; silent
f="$V/$KEY/0a1b2c3d-1111-2222-3333-444455556666"
if [ -f "$f" ] && [ "$(wc -l < "$f" | tr -d ' ')" = 1 ] && grep -q "$rec_re" "$f"; then ok; else ko "no single record in $f: $(cat "$f" 2>&1)"; fi
now=$(date +%s); t=$(cut -f1 "$f")
if [ $((now - t)) -ge 0 ] && [ $((now - t)) -lt 60 ]; then ok; else ko "epoch $t is not now ($now)"; fi

name="second start of the session (resume): appended"
run "$(json 0a1b2c3d-1111-2222-3333-444455556666)"; silent
if [ "$(grep -c "$rec_re" "$f")" = 2 ]; then ok; else ko "not two records: $(cat "$f")"; fi

name="owner only: directories 700, the record 600"
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) ok; ok; ok ;;
  *)
    [ "$(ls -ld "$V" | cut -c1-10)" = drwx------ ] && ok || ko "versions/: $(ls -ld "$V")"
    [ "$(ls -ld "$V/$KEY" | cut -c1-10)" = drwx------ ] && ok || ko "project dir: $(ls -ld "$V/$KEY")"
    [ "$(ls -l "$f" | cut -c1-10)" = -rw------- ] && ok || ko "record: $(ls -l "$f")"
    ;;
esac

name="a project without ai/ and with the dashboard off still gets a record"
[ ! -e "$P/ai" ] && ok || ko "fixture: the project must not be an SDD project"
out=$(printf '%s' "$(json sess-dashboard-off)" | HOME="$H" CLAUDE_PLUGIN_ROOT="$T/plugin" CLAUDE_PROJECT_DIR="$P" \
  REGENT_DASHBOARD=0 CLAUDE_PLUGIN_OPTION_DASHBOARD=false "$BASH" "$HOOK" 2>&1); code=$?; err=""
silent
[ -f "$V/$KEY/sess-dashboard-off" ] && ok || ko "no record with the dashboard off"

name="no CLAUDE_PROJECT_DIR: the hook's directory is the project, the key as Claude Code's transcript directory"
out=$(cd "$P" && printf '%s' "$(json sess-pwd)" | HOME="$H" CLAUDE_PLUGIN_ROOT="$T/plugin" CLAUDE_PROJECT_DIR= "$BASH" "$HOOK" 2>&1); code=$?; err=""
silent
[ -f "$V/$KEY/sess-pwd" ] && ok || ko "no record under $KEY: $(ls -R "$V")"
# the same key usage.sh and opt_file use
lk=$(cd "$P" && . "$HERE/../lib/regent-options.sh" && proj_key)
[ "$lk" = "$KEY" ] && ok || ko "proj_key '$lk' is not '$KEY'"

rm -rf "$H/.cache"
name="bad or missing session_id: nothing written"
for s in '../evil' 'a b' 'a/b' "$(printf 'x%.0s' $(seq 1 65))" ''; do
  run "$(json "$s")"; silent
done
run '{"hook_event_name":"SessionStart"}'; silent
run ''; silent
run 'not json at all'; silent
nothing

name="plugin.json missing, without a version or with an invalid one: nothing written"
mv "$T/plugin/.claude-plugin/plugin.json" "$T/plugin.json"
run "$(json sess-a)"; silent; nothing
printf '{\n  "name": "regent"\n}\n' > "$T/plugin/.claude-plugin/plugin.json"
run "$(json sess-a)"; silent; nothing
printf '{\n  "version": "1.7.0 beta"\n}\n' > "$T/plugin/.claude-plugin/plugin.json"
run "$(json sess-a)"; silent; nothing
printf '{\n  "version": "%s"\n}\n' "$(printf '1%.0s' $(seq 1 41))" > "$T/plugin/.claude-plugin/plugin.json"
run "$(json sess-a)"; silent; nothing
printf '{\n  "version": ""\n}\n' > "$T/plugin/.claude-plugin/plugin.json"
run "$(json sess-a)"; silent; nothing

name="the first version line counts; a version without a newline at the end of the file is read"
printf '{\n  "version": "2.0.0-rc.1+sha.abc"\n}' > "$T/plugin/.claude-plugin/plugin.json"
run "$(json sess-b)"; silent
grep -q '	2\.0\.0-rc\.1+sha\.abc$' "$V/$KEY/sess-b" 2>/dev/null && ok || ko "version not recorded: $(cat "$V/$KEY/sess-b" 2>&1)"
printf '{\n  "version": "1.7.0",\n  "x": {\n    "version": "9.9.9"\n  }\n}\n' > "$T/plugin/.claude-plugin/plugin.json"
run "$(json sess-d)"; silent
grep -q '	1\.7\.0$' "$V/$KEY/sess-d" 2>/dev/null && ok || ko "not the first version: $(cat "$V/$KEY/sess-d" 2>&1)"

name="pruning: records older than 30 days and empty project directories go, at most once a day"
rm -rf "$H/.cache"; mkdir -p "$V/old-project" "$V/$KEY"
printf '1\t1.0.0\n' > "$V/old-project/s-old"; touch -t 200001010000 "$V/old-project/s-old"
printf '1\t1.0.0\n' > "$V/$KEY/s-old"; touch -t 200001010000 "$V/$KEY/s-old"
printf '1\t1.0.0\n' > "$V/$KEY/s-recent"
run "$(json sess-e)"; silent
[ ! -e "$V/old-project" ] && ok || ko "the old project's directory is still there"
[ ! -e "$V/$KEY/s-old" ] && ok || ko "a record older than 30 days is still there"
[ -f "$V/$KEY/s-recent" ] && [ -f "$V/$KEY/sess-e" ] && ok || ko "a recent record was deleted"
[ -f "$V/.pruned" ] && ok || ko "no .pruned marker"
mkdir -p "$V/old-project"; printf '1\t1.0.0\n' > "$V/old-project/s-old"; touch -t 200001010000 "$V/old-project/s-old"
run "$(json sess-e)"; silent
[ -f "$V/old-project/s-old" ] && ok || ko "pruned twice within a day"
touch -t 200001010000 "$V/.pruned"
run "$(json sess-e)"; silent
[ ! -e "$V/old-project" ] && ok || ko "not pruned after a day"
[ -f "$V/.pruned" ] && [ -n "$(find "$V/.pruned" -mmin -5)" ] && ok || ko "the marker was not renewed"

name="a resumed session older than 30 days keeps its records (the append comes first)"
printf '1\t1.6.0\n' > "$V/$KEY/s-resumed"; touch -t 200001010000 "$V/$KEY/s-resumed" "$V/.pruned"
run "$(json s-resumed)"; silent
[ "$(wc -l < "$V/$KEY/s-resumed" 2>/dev/null | tr -d ' ')" = 2 ] && ok || ko "the earlier record was pruned"

name="macOS /bin/bash 3.2"
if [ -x /bin/bash ]; then
  run "$(json sess-bash32)" /bin/bash; silent
  grep -q "$rec_re" "$V/$KEY/sess-bash32" 2>/dev/null && ok || ko "no record under /bin/bash ($(/bin/bash -c 'echo $BASH_VERSION'))"
else ok; fi

name="hooks.json: its own SessionStart group, startup|resume|clear (no compact), synchronous"
# the matcher of the group the hook's entry is in: the last matcher line above it, after "SessionStart"
m=$(awk '/"SessionStart"/ { s = 1 } /"SubagentStart"/ { s = 0 } s && /"matcher"/ { m = $0 } s && /run-version\.sh/ { print m; exit }' "$HOOKS_JSON")
case "$m" in *'"matcher": "startup|resume|clear"'*) ok ;; *) ko "matcher of run-version.sh: '$m'" ;; esac
[ "$(grep -c 'run-version\.sh' "$HOOKS_JSON")" = 1 ] && ok || ko "run-version.sh not registered exactly once"
awk '/run-version\.sh/ { f = 1; next } f && /\}/ { exit } f && /"async"/ { bad = 1 } END { exit bad }' "$HOOKS_JSON" && ok || ko "the hook is async"

echo "run-version tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
