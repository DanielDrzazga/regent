#!/usr/bin/env bash
# Tests for scripts/autopilot/notify.sh — the notification of a new park: the command gets the issue as arguments and as
# environment variables only, never inside its text; the runner's secrets stay out; a failing or a hanging command
# changes nothing but a log line and a WARN. notify_park runs in a bash that sources autopilot.sh (no command), in a
# fixture project, with a recorder script as the command; no network, no tracker, no claude.
# Usage: bash scripts/tests/autopilot-notify.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-notify-test.XXXXXX")
[ -n "$T" ] && [ -d "$T" ] || { echo "autopilot-notify.test.sh: no temp directory"; exit 1; }
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

export TZ=UTC LC_ALL=C
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
P="$T/proj"; H="$T/aphome"; REC="$T/rec"
mkdir -p "$P/ai/docs" "$H" "$T/home" "$REC"
echo "# Architecture" > "$P/ai/docs/architecture.md"

# the recorder: one file per call with the arguments (one per line, in brackets) and the notification's environment
cat > "$T/recorder.sh" <<'EOF'
#!/bin/bash
f="$RECORD_DIR/call.$$"
{
  printf 'ARGC=%s\n' "$#"
  i=1; for a in "$@"; do printf 'ARG%s=[%s]\n' "$i" "$a"; i=$((i + 1)); done
  printf 'ARG0=[%s]\n' "$0"
  env | grep -E '^REGENT_NOTIFY_|^REGENT_TRACKER_TOKEN=|^REGENT_GIT_TOKEN=|^REGENT_TRELLO_KEY=|^REGENT_JIRA_EMAIL=|^ANTHROPIC_API_KEY=|^REGENT_REPORT_WEBHOOK=|^CLAUDE_CODE_OAUTH_TOKEN=' | sort
  printf 'CWD=%s\n' "$(pwd)"
  printf 'STDIN=[%s]\n' "$(cat 2>/dev/null | head -c 20)"
  printf 'STDIN_TTY=%s\n' "$([ -t 0 ] && echo yes || echo no)"
} > "$f"
echo "SHOULD-NOT-REACH-THE-LOG: stdout of the notification"
echo "SHOULD-NOT-REACH-THE-LOG: stderr of the notification" >&2
exit "${RECORD_EXIT:-0}"
EOF
chmod +x "$T/recorder.sh"

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_eq()  { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
expect_has() { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not() { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
calls() { ls "$REC" | wc -l | tr -d ' '; }
last() { cat "$REC/$(ls -t "$REC" | head -n 1)" 2>/dev/null; }
reset() { rm -rf "$REC" "$H/ticks.log" "$T/pwned"; mkdir -p "$REC"; }
conf() { printf '%s\n' "enabled = true" "tracker = github" "tracker.project = acme/app" "allowed_authors = alice" "$@" > "$P/ai/autopilot.conf"; }

# run <script>: the script after sourcing autopilot.sh and loading the config and the env file; env of the test in ENVX
ENVX=""
run() {
  out=$(cd "$P" && env HOME="$T/home" REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/autopilot.env" REGENT_AUTOPILOT_NOW="$NOW" \
    RECORD_DIR="$REC" $ENVX "$BASH" -c '
      . "$1"; config_load >/dev/null || exit 9
      config_load_env
      eval "$2"' _ "$AP" "$1" 2>&1)
  code=$?
}
ticks() { cat "$H/ticks.log" 2>/dev/null; }

# ------------------------------------------------------------------ off
name="empty notify.command: nothing runs, nothing is logged"
reset; conf "notify.command ="; : > "$T/autopilot.env"
run 'notify_park 7 needs-human apply "why" https://example.test/7; echo rc=$?'
expect_has "rc=0"
expect_eq "$(calls)" 0
expect_eq "$(ticks)" ""

# ------------------------------------------------------------------ argv and environment
name="the command gets the issue as arguments and as environment, in the project root, stdin /dev/null"
reset; conf "notify.command = $T/recorder.sh \"\$@\""
run 'ATTN_TODO="answer in a comment"; notify_park 7 needs-human apply "which db?" https://example.test/7; echo rc=$?'
expect_has "rc=0"
expect_eq "$(calls)" 1
r=$(last)
out=$r
expect_has "ARGC=5"
expect_has "ARG1=[7]"
expect_has "ARG2=[apply]"
expect_has "ARG3=[needs-human]"
expect_has "ARG4=[which db?]"
expect_has "ARG5=[https://example.test/7]"
expect_has "REGENT_NOTIFY_KEY=7"
expect_has "REGENT_NOTIFY_STEP=apply"
expect_has "REGENT_NOTIFY_OUTCOME=needs-human"
expect_has "REGENT_NOTIFY_REASON=which db?"
expect_has "REGENT_NOTIFY_URL=https://example.test/7"
expect_has "REGENT_NOTIFY_TODO=answer in a comment"
expect_has "REGENT_NOTIFY_PROJECT=proj"
expect_has "REGENT_NOTIFY_HOST="
expect_has "CWD=$P"
expect_has "STDIN=[]"
expect_has "STDIN_TTY=no"

name="the command and its watchdog run in a subshell — a watchdog killed at once never runs the tick's EXIT trap"
reset; conf "notify.command = $T/recorder.sh"
ENVX="RECORD_EXIT=7"
run 'wait() { [ "$BASH_SUBSHELL" -gt 0 ] || echo TOP-LEVEL-WAIT; builtin wait "$@"; }; notify_park 7 needs-human apply "why" https://example.test/7; echo rc=$?'
ENVX=""
expect_has "rc=0"; expect_has "(exit 7)"; expect_not "TOP-LEVEL-WAIT"

name="a program alone (a bare path, no shell syntax) gets the five arguments without \"\$@\""
reset; conf "notify.command = $T/recorder.sh"
run 'ATTN_TODO="t"; notify_park 7 needs-human apply "which db?" https://example.test/7; echo rc=$?'
expect_has "rc=0"
expect_eq "$(calls)" 1
out=$(last)
expect_has "ARGC=5"
expect_has "ARG1=[7]"
expect_has "ARG2=[apply]"
expect_has "ARG3=[needs-human]"
expect_has "ARG4=[which db?]"
expect_has "ARG5=[https://example.test/7]"
expect_has "REGENT_NOTIFY_KEY=7"

name="a bare ~/ path is expanded to HOME and gets the arguments too; a snippet keeps the shell"
reset; mkdir -p "$T/home/bin"; cp "$T/recorder.sh" "$T/home/bin/rec.sh"
conf "notify.command = ~/bin/rec.sh"
run 'notify_park 7 failed verify "boom" -; echo rc=$?'
expect_eq "$(calls)" 1
out=$(last)
expect_has "ARGC=5"
expect_has "ARG3=[failed]"
reset; conf "notify.command = $T/recorder.sh \"\$@\" # a comment"
run 'notify_park 7 failed verify "boom" -'
out=$(last)
expect_has "ARGC=5"

name="the first word of a snippet is not run with the arguments appended: echo \$# in a snippet sees them once"
reset; conf "notify.command = printf '%s' \"\$#\" > $REC/count"
run 'notify_park 7 failed verify "boom" -'
expect_eq "$(cat "$REC/count" 2>/dev/null)" "5"

name="ticks.log gets NOTIFY <key> <kind> ok; the command's output is never logged nor printed"
reset; conf "notify.command = $T/recorder.sh \"\$@\""
run 'notify_park 7 needs-human apply "r" -'
expect_not "SHOULD-NOT-REACH-THE-LOG"
expect_eq "$(ticks | grep -c ' NOTIFY 7 needs-human ok$')" 1
expect_eq "$(ticks | grep -c 'SHOULD-NOT-REACH-THE-LOG')" 0

# ------------------------------------------------------------------ injection
name="a reason with shell syntax reaches the command verbatim as an argument and a variable, and runs nothing"
reset; conf "notify.command = $T/recorder.sh \"\$@\""
evil='$(touch '"$T"'/pwned)"; rm -rf x `touch '"$T"'/pwned2` '"'"'; touch '"$T"'/pwned3'
printf '%s' "$evil" > "$T/evil.txt"
ENVX="EVIL_FILE=$T/evil.txt"
run 'notify_park 7 needs-human apply "$(cat "$EVIL_FILE")" https://example.test/7; echo rc=$?'
ENVX=""
r=$(last); out=$r
expect_has "ARG4=[$evil]"
expect_has "REGENT_NOTIFY_REASON=$evil"
[ ! -e "$T/pwned" ] && [ ! -e "$T/pwned2" ] && [ ! -e "$T/pwned3" ] && ok || bad "the reason was executed"

name="the issue's text is never part of the -c string: a command that echoes \$0 sees only regent-notify"
reset; conf "notify.command = echo \"\$4\" > $REC/echoed; printf '%s' \"\$0\" > $REC/zero"
run 'notify_park 7 needs-human apply "\$(touch '"$T"'/pwned)" -'
expect_eq "$(cat "$REC/zero" 2>/dev/null)" "regent-notify"
expect_eq "$(cat "$REC/echoed" 2>/dev/null)" '$(touch '"$T"'/pwned)'
[ ! -e "$T/pwned" ] && ok || bad "executed"

# ------------------------------------------------------------------ secrets
name="the runner's secrets and the Claude login are not passed on; the notification's own variables are"
reset; conf "notify.command = $T/recorder.sh \"\$@\""
ENVX="REGENT_TRACKER_TOKEN=tok-SECRET-1 REGENT_GIT_TOKEN=git-SECRET-2 REGENT_TRELLO_KEY=trello-SECRET-3 REGENT_JIRA_EMAIL=jira-SECRET-4 ANTHROPIC_API_KEY=anth-SECRET-5 REGENT_REPORT_WEBHOOK=https://hook-SECRET-6 CLAUDE_CODE_OAUTH_TOKEN=oauth-SECRET-7"
run 'notify_park 7 needs-human apply "r" -'
ENVX=""
r=$(last); out=$r
expect_eq "$(calls)" 1
for s in SECRET-1 SECRET-2 SECRET-3 SECRET-4 SECRET-5 SECRET-6 SECRET-7; do expect_not "$s"; done
expect_not "REGENT_TRACKER_TOKEN="
expect_has "REGENT_NOTIFY_KEY=7"

name="a token in the env file is stripped as well"
reset; printf 'REGENT_TRACKER_TOKEN=file-SECRET-8\nREGENT_GIT_TOKEN=file-SECRET-9\n' > "$T/autopilot.env"
run 'notify_park 7 needs-human apply "r" -'
r=$(last); out=$r
expect_not "SECRET-8"
expect_not "SECRET-9"
: > "$T/autopilot.env"

# ------------------------------------------------------------------ failure and timeout
name="exit 1: a WARN, NOTIFY … failed exit=1 in ticks.log, the function still returns 0"
reset; conf "notify.command = $T/recorder.sh \"\$@\""
ENVX="RECORD_EXIT=1"
run 'notify_park 7 needs-human apply "r" -; echo rc=$?'
ENVX=""
expect_has "WARN  notify.command failed for 7 (exit 1)"
expect_has "rc=0"
expect_not "SHOULD-NOT-REACH-THE-LOG"
expect_eq "$(ticks | grep -c ' NOTIFY 7 needs-human failed exit=1$')" 1
expect_eq "$(calls)" 1

name="a command that does not exist: failed exit=127, return 0"
reset; conf "notify.command = $T/no-such-script.sh"
run 'notify_park 8 failed apply "r" -; echo rc=$?'
expect_has "WARN  notify.command failed for 8 (exit 127)"
expect_has "rc=0"
expect_eq "$(ticks | grep -c ' NOTIFY 8 failed failed exit=127$')" 1

name="a command that outlives REGENT_NOTIFY_TIMEOUT is ended: timeout within about 2 s, the rest of the command never runs"
reset; conf "notify.command = sleep 5; touch $T/after-sleep"
ENVX="REGENT_NOTIFY_TIMEOUT=1"
s=$(date +%s)
run 'notify_park 7 needs-human apply "r" -; echo rc=$?'
e=$(date +%s)
ENVX=""
[ $((e - s)) -le 3 ] && ok || bad "took $((e - s)) s"
expect_has "WARN  notify.command failed for 7 (no end within 1s)"
expect_has "rc=0"
expect_eq "$(ticks | grep -c ' NOTIFY 7 needs-human timeout$')" 1
sleep 5
[ ! -e "$T/after-sleep" ] && ok || bad "the command went on after the timeout"

name="a timeout ends the grandchild too, not only the shell (a process group, with setsid)"
if command -v setsid >/dev/null 2>&1; then
  reset; rm -f "$T/gc.pid"
  conf "notify.command = sleep 30 & echo \$! > $T/gc.pid; wait"
  ENVX="REGENT_NOTIFY_TIMEOUT=1"
  run 'notify_park 7 needs-human apply "r" -; echo rc=$?'
  ENVX=""
  expect_has "(no end within 1s)"
  gp=$(cat "$T/gc.pid" 2>/dev/null)
  sleep 1
  if [ -n "$gp" ] && kill -0 "$gp" 2>/dev/null; then bad "the grandchild $gp (sleep 30) is still running"; kill "$gp" 2>/dev/null; else ok; fi
else
  echo "SKIP  the timeout of a grandchild — no setsid"; ok
fi

name="an invalid REGENT_NOTIFY_TIMEOUT falls back to the default (30 s): a quick command is not cut"
reset; conf "notify.command = $T/recorder.sh \"\$@\""
ENVX="REGENT_NOTIFY_TIMEOUT=abc"
run 'notify_park 7 needs-human apply "r" -; echo rc=$?'
ENVX=""
expect_eq "$(ticks | grep -c ' NOTIFY 7 needs-human ok$')" 1

# ------------------------------------------------------------------ the env file wins over the conf
name="REGENT_NOTIFY_COMMAND in the env file wins over notify.command of the conf"
reset; conf "notify.command = $T/never-runs.sh"
printf 'REGENT_NOTIFY_COMMAND=%s\n' "$T/recorder.sh" > "$T/autopilot.env"
run 'notify_park 7 needs-human apply "r" -; echo rc=$?'
expect_eq "$(calls)" 1
expect_not "WARN"
name="… and with the conf empty, the env file alone turns it on"
reset; conf "notify.command ="
run 'notify_park 7 needs-human apply "r" -'
expect_eq "$(calls)" 1
name="… an empty REGENT_NOTIFY_COMMAND leaves the conf in force"
reset; conf "notify.command = $T/recorder.sh \"\$@\""; printf 'REGENT_NOTIFY_COMMAND=\n' > "$T/autopilot.env"
run 'notify_park 7 needs-human apply "r" -'
expect_eq "$(calls)" 1
: > "$T/autopilot.env"

# ------------------------------------------------------------------ shadow mode
name="shadow mode: no notification"
reset; conf "notify.command = $T/recorder.sh \"\$@\""
run 'AP_SHADOW=1; notify_park 7 needs-human apply "r" -; echo rc=$?'
expect_has "rc=0"
expect_eq "$(calls)" 0

echo "autopilot-notify.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
