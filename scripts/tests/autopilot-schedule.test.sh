#!/usr/bin/env bash
# Tests for `autopilot.sh schedule print|install|remove` (scripts/autopilot/schedule.sh) — a fixture project, HOME in
# a temp dir, `uname` faked through REGENT_AUTOPILOT_UNAME, fake `launchctl` and `systemctl` first on PATH that log
# their arguments. Nothing is installed on the machine.
# Usage: bash scripts/tests/autopilot-schedule.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-schedule-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
P="$T/my proj"
H="$T/state"
pass=0
fail=0
name=""
out=""
code=0

mkdir -p "$P/ai/docs" "$T/bin" "$T/home"
printf 'enabled = true\ntracker = github\ntracker.project = acme/app\nallowed_authors = alice\n' > "$P/ai/autopilot.conf"
for t in launchctl systemctl; do
  printf '#!/bin/sh\necho "%s $*" >> "$FAKE_LOG"\nexit ${FAKE_FAIL:-0}\n' "$t" > "$T/bin/$t"
  chmod +x "$T/bin/$t"
done
LOG="$T/calls.log"

# run <uname> <args…>: autopilot.sh in the project with a temp HOME and state directory
run() {
  local os=$1; shift
  : > "$LOG"
  out=$(cd "$P" && env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" FAKE_LOG="$LOG" \
    REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_UNAME="$os" REGENT_AUTOPILOT_UID=501 \
    "$BASH" "$AP" schedule "$@" 2>&1)
  code=$?
}
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_call() { grep -qF -- "$1" "$LOG" && ok || bad "missing call: $1 (calls: $(tr '\n' '|' < "$LOG"))"; }
expect_no_calls() { [ ! -s "$LOG" ] && ok || bad "unexpected calls: $(tr '\n' '|' < "$LOG")"; }
home_files() { (cd "$T/home" && find . -type f | sort); }

SUM=$(cd "$P" && pwd | cksum | cut -d' ' -f1)
ID="my-proj-$SUM"                 # the job's name: the state directory's name without the space
STATE="$H/my proj-$SUM"
PLIST="$T/home/Library/LaunchAgents/com.regent.autopilot.$ID.plist"
UNITS="$T/home/.config/systemd/user"
SCRIPT=$(cd "$HERE/.." && pwd)/autopilot.sh

# --- print -----------------------------------------------------------------------------------------------
name="print, macOS: the plist with the project, the interval, bash, the script and tick; the bootstrap command"
run Darwin print
expect_code 0
expect_has "<string>$P</string>"
expect_has "<key>StartInterval</key>"
expect_has "<integer>900</integer>"
expect_has "<string>$BASH</string>"
expect_has "<string>$SCRIPT</string>"
expect_has "<string>tick</string>"
expect_has "<string>$STATE/schedule.log</string>"
expect_has "<key>REGENT_AUTOPILOT_HOME</key>"
expect_has "launchctl bootstrap gui/501"
expect_has "caffeinate -s"
expect_no_calls
[ -z "$(home_files)" ] && ok || bad "print wrote files: $(home_files)"

name="print, macOS: --every 30"
run Darwin print --every 30
expect_has "<integer>1800</integer>"

name="print, macOS: the plist is valid XML"
if command -v plutil >/dev/null 2>&1; then
  run Darwin print
  printf '%s\n' "$out" | sed -n '/^<?xml/,/^<\/plist>/p' > "$T/p.plist"
  plutil -lint "$T/p.plist" >/dev/null 2>&1 && ok || bad "plutil -lint failed"
else ok; fi

name="print, Linux: the service and timer with the project, the interval and tick; the crontab line"
run Linux print --every 20
expect_code 0
expect_has "WorkingDirectory=$P"
expect_has "ExecStart=\"$BASH\" \"$SCRIPT\" tick"
expect_has "OnUnitActiveSec=20min"
expect_has "SuccessExitStatus=3 10 11 12"
expect_has "systemctl --user enable --now regent-autopilot-$ID.timer"
expect_has "*/20 * * * * cd '$P' && "
expect_has "tick >> '$STATE/schedule.log' 2>&1"
expect_no_calls

name="print, Linux: whole hours in cron"
run Linux print --every 120
expect_has "0 */2 * * * cd"

name="print, Git Bash: the schtasks command with the interval, the project and tick"
run MINGW64_NT-10.0 print
expect_code 0
expect_has "schtasks /Create /F /SC MINUTE /MO 15"
expect_has "cd '$P'"
expect_has "tick >>"

name="print: --every out of range or not a number → exit 2"
run Darwin print --every 0;   expect_code 2
run Darwin print --every 1441; expect_code 2
run Darwin print --every x;   expect_code 2

name="schedule without an action → usage, exit 2"
run Darwin
expect_code 2

name="print outside a project with ai/autopilot.conf → exit 2"
out=$(cd "$T" && env HOME="$T/home" REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_UNAME=Darwin "$BASH" "$AP" schedule print 2>&1); code=$?
expect_code 2
expect_has "no ai/autopilot.conf"

# --- systemd and cron escaping (paths with a space, % and $) ----------------------------------------------
# the plugin's scripts under a path with % and $ (ExecStart= expands $), the project and the home with all three
PL="$T/pl 1%a\$b"
mkdir -p "$PL"
cp -R "$HERE/.." "$PL/scripts"
P2="$T/pr 2%c\$d"
H2="$T/st 3%e\$f"
mkdir -p "$P2/ai/docs"
cp "$P/ai/autopilot.conf" "$P2/ai/autopilot.conf"
SUM2=$(cd "$P2" && pwd | cksum | cut -d' ' -f1)
LOG2="$H2/pr 2%c\$d-$SUM2/schedule.log"
# run2 <uname> <dir> <args…>: the copied autopilot.sh in <dir> with the home H2
run2() {
  local os=$1 dir=$2; shift 2
  : > "$LOG"
  out=$(cd "$dir" && env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" FAKE_LOG="$LOG" \
    REGENT_AUTOPILOT_HOME="$H2" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_UNAME="$os" REGENT_AUTOPILOT_UID=501 \
    "$BASH" "$PL/scripts/autopilot.sh" schedule "$@" 2>&1)
  code=$?
}
# the expected values: % → %% everywhere; $ → $$ in ExecStart= only; paths unquoted, the space as it is
pct() { printf '%s' "$1" | sed 's/%/%%/g'; }
name="print, Linux: WorkingDirectory=, Environment=, ExecStart=, StandardOutput=append: escaped for systemd"
run2 Linux "$P2" print
expect_code 0
expect_line() { printf '%s\n' "$out" | grep -qxF -- "$1" && ok || bad "missing line: $1"; }
expect_line "WorkingDirectory=$(pct "$P2")"
expect_line "Environment=\"REGENT_AUTOPILOT_HOME=$(pct "$H2")\""
expect_line "ExecStart=\"$(pct "$BASH" | sed 's/\$/$$/g')\" \"$(pct "$PL/scripts/autopilot.sh" | sed 's/\$/$$/g')\" tick"
expect_line "StandardOutput=append:$(pct "$LOG2")"
expect_line "StandardError=append:$(pct "$LOG2")"

name="print, Linux: the crontab line escapes % as \\%"
expect_has "cd '$(printf '%s' "$P2" | sed 's/%/\\%/g')' && "
expect_has ">> '$(printf '%s' "$LOG2" | sed 's/%/\\%/g')' 2>&1"
printf '%s\n' "$out" | grep -F -- "* * * *" | grep -q '[^\\]%' && bad "an unescaped % in the crontab line" || ok

name="install, Linux: a project path with \" → exit 2, the ERROR, no unit written"
P3="$T/pr \"q"
mkdir -p "$P3/ai/docs"
cp "$P/ai/autopilot.conf" "$P3/ai/autopilot.conf"
run2 Linux "$P3" install
expect_code 2
expect_has "ERROR systemd cannot take the path '$P3' safely — move it"
[ -z "$(home_files)" ] && ok || bad "files written: $(home_files)"
expect_no_calls
run2 Linux "$P3" print
expect_code 2
run2 Darwin "$P3" print
expect_code 0
rm -rf "$PL" "$P3"

# --- install / remove ------------------------------------------------------------------------------------
name="install, macOS: writes the plist, bootstraps it"
run Darwin install
expect_code 0
[ -f "$PLIST" ] && ok || bad "no plist at $PLIST"
expect_call "launchctl bootstrap gui/501 $PLIST"
expect_has "OK launchd agent com.regent.autopilot.$ID"
grep -q "<integer>900</integer>" "$PLIST" && ok || bad "plist without the interval"

name="install, macOS, again: boots the old job out first"
run Darwin install --every 5
expect_code 0
expect_call "launchctl bootout gui/501/com.regent.autopilot.$ID"
expect_call "launchctl bootstrap gui/501 $PLIST"
grep -q "<integer>300</integer>" "$PLIST" && ok || bad "plist not replaced"

name="remove, macOS: boots out, no file left under HOME"
run Darwin remove
expect_code 0
expect_call "launchctl bootout gui/501/com.regent.autopilot.$ID"
[ -z "$(home_files)" ] && ok || bad "files left: $(home_files)"

name="remove, macOS, nothing installed: no call, exit 0"
run Darwin remove
expect_code 0
expect_has "no autopilot job installed"
expect_no_calls

name="install, macOS: launchctl fails → exit 1"
FAKE_FAIL=5 run Darwin install
expect_code 1
expect_has "ERROR launchctl bootstrap"
run Darwin remove

name="install, Linux: writes service + timer, daemon-reload, enable --now"
run Linux install --every 10
expect_code 0
[ -f "$UNITS/regent-autopilot-$ID.service" ] && [ -f "$UNITS/regent-autopilot-$ID.timer" ] && ok || bad "units missing"
grep -q "OnUnitActiveSec=10min" "$UNITS/regent-autopilot-$ID.timer" && ok || bad "timer without the interval"
expect_call "systemctl --user daemon-reload"
expect_call "systemctl --user enable --now regent-autopilot-$ID.timer"

name="remove, Linux: disable --now, daemon-reload, no file left under HOME"
run Linux remove
expect_code 0
expect_call "systemctl --user disable --now regent-autopilot-$ID.timer"
expect_call "systemctl --user daemon-reload"
[ -z "$(home_files)" ] && ok || bad "files left: $(home_files)"

name="install / remove on Git Bash: print only, exit 2, nothing written"
run MSYS_NT-10.0 install
expect_code 2
expect_has "not available on Windows"
run MSYS_NT-10.0 remove
expect_code 2
[ -z "$(home_files)" ] && ok || bad "files written: $(home_files)"

name="install: enabled = false is reported"
sed -i.bak 's/^enabled = true/enabled = false/' "$P/ai/autopilot.conf" && rm -f "$P/ai/autopilot.conf.bak"
run Darwin install
expect_has "enabled = false"
run Darwin remove

# --- --all: one job for every project of the projects file (projects.sh) ------------------------------------------
PF="$T/autopilot.projects"
printf '%s\t1\n' "$P" > "$PF"
ALLPLIST="$T/home/Library/LaunchAgents/com.regent.autopilot.all.plist"
# runall <uname> <args…>: schedule … --all from a directory that is no project
runall() {
  local os=$1; shift
  : > "$LOG"
  out=$(cd "$T" && env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" FAKE_LOG="$LOG" \
    REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_UNAME="$os" REGENT_AUTOPILOT_UID=501 \
    REGENT_AUTOPILOT_PROJECTS="$PF" "$BASH" "$AP" schedule "$@" 2>&1)
  code=$?
}

name="print --all, macOS: one job running tick --all, no WorkingDirectory, the projects file in its environment"
runall Darwin print --all
expect_code 0
expect_has "com.regent.autopilot.all"
expect_has "<string>tick</string>"
expect_has "<string>--all</string>"
expect_not "WorkingDirectory"
expect_has "<key>REGENT_AUTOPILOT_PROJECTS</key>"
expect_has "<string>$PF</string>"
expect_has "<string>$H/schedule-all.log</string>"
expect_no_calls
if command -v plutil >/dev/null 2>&1; then
  printf '%s\n' "$out" | sed -n '/^<?xml/,/^<\/plist>/p' > "$T/a.plist"
  plutil -lint "$T/a.plist" >/dev/null 2>&1 && ok || bad "plutil -lint failed"
else ok; fi

name="print --all, Linux: the units and the crontab line without a project directory"
runall Linux print --all --every 10
expect_code 0
expect_has "ExecStart=\"$BASH\" \"$SCRIPT\" tick --all"
expect_not "WorkingDirectory"
expect_has "regent-autopilot-all.timer"
expect_has "*/10 * * * * PATH="
expect_not " cd "

name="print --all with an invalid projects file → exit 2"
printf 'relative\t1\n' > "$T/bad.projects"
out=$(cd "$T" && env HOME="$T/home" REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_UNAME=Darwin REGENT_AUTOPILOT_PROJECTS="$T/bad.projects" "$BASH" "$AP" schedule print --all 2>&1); code=$?
expect_code 2
expect_has "is not an absolute path"

name="install --all, macOS: one plist, bootstrapped; a job of a single project still installed is named"
run Darwin install
runall Darwin install --all
expect_code 0
[ -f "$ALLPLIST" ] && ok || bad "no plist at $ALLPLIST"
expect_call "launchctl bootstrap gui/501 $ALLPLIST"
expect_has "tick --all every 15 min for the projects in $PF"
expect_has "WARN  a job of a single project is installed too: $PLIST"
run Darwin remove

name="remove --all, macOS: boots out, no file left under HOME"
runall Darwin remove --all
expect_code 0
expect_call "launchctl bootout gui/501/com.regent.autopilot.all"
[ -z "$(home_files)" ] && ok || bad "files left: $(home_files)"

name="install --all then remove --all, Linux: no file left"
runall Linux install --all
expect_code 0
[ -f "$UNITS/regent-autopilot-all.service" ] && [ -f "$UNITS/regent-autopilot-all.timer" ] && ok || bad "units missing"
expect_call "systemctl --user enable --now regent-autopilot-all.timer"
runall Linux remove --all
expect_code 0
[ -z "$(home_files)" ] && ok || bad "files left: $(home_files)"

# --- loop ------------------------------------------------------------------------------------------------
# a disabled project: each tick exits 11 at once, no tracker call; `sleep` faked so the loop does not wait
printf '#!/bin/sh\necho "sleep $*" >> "$FAKE_LOG"\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
L="$T/loop proj"
mkdir -p "$L/ai/docs"
printf 'enabled = false\ntracker = github\ntracker.project = acme/app\nallowed_authors = alice\n' > "$L/ai/autopilot.conf"
LSTATE="$H/loop proj-$(cd "$L" && pwd | cksum | cut -d' ' -f1)"

name="loop, Linux: two ticks into schedule.log, a sleep of --every minutes between them, no unit written"
: > "$LOG"
out=$(cd "$L" && env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" FAKE_LOG="$LOG" \
  REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_UNAME=Linux REGENT_AUTOPILOT_LOOP_MAX=2 \
  "$BASH" "$AP" schedule loop --every 5 2>&1)
code=$?
expect_code 0
expect_has "loop: tick every 5 min in $L — output to $LSTATE/schedule.log"
[ "$(grep -c '^--- .* tick$' "$LSTATE/schedule.log" 2>/dev/null)" = 2 ] && ok || bad "schedule.log: $(cat "$LSTATE/schedule.log" 2>&1)"
[ "$(grep -c '^exit 11$' "$LSTATE/schedule.log" 2>/dev/null)" = 2 ] && ok || bad "ticks did not exit 11"
[ "$(cat "$LOG")" = "sleep 300" ] && ok || bad "calls: $(tr '\n' '|' < "$LOG")"
[ -z "$(home_files)" ] && ok || bad "files under HOME: $(home_files)"

name="loop --every 0: refused"
run Linux loop --every 0
expect_code 2
expect_has "ERROR --every takes whole minutes"

echo "autopilot-schedule.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
