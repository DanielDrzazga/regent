#!/usr/bin/env bash
# schedule.sh — the OS job that runs `autopilot.sh tick` every few minutes (docs/autopilot.md#scheduling).
#
# Sourced by scripts/autopilot.sh (not run on its own), in the project root. The job runs `tick` every N minutes
# whatever the window says — the tick's own gate decides (enabled, kill switch, window, lock). One job per project:
#   macOS   a launchd agent  ~/Library/LaunchAgents/com.regent.autopilot.<id>.plist  (launchctl bootstrap gui/<uid>)
#   Linux   a systemd user service + timer  ~/.config/systemd/user/regent-autopilot-<id>.{service,timer}
#           (systemctl --user); a crontab line as the alternative (printed only)
#   Windows (Git Bash) the schtasks command (printed only)
# <id> is <project directory name>-<cksum of its path>, the name of the project's state directory. The job runs the
# absolute paths of this bash and of this autopilot.sh — a plugin update moves the plugin, so run `schedule install`
# again after one. Its stdout and stderr go to <autopilot home>/<project>-<sum>/schedule.log; the TICK lines also to ticks.log.
# The job's environment: PATH as it is when you install (launchd and systemd start jobs with a minimal one, without
# claude, jq), and REGENT_AUTOPILOT_HOME, REGENT_AUTOPILOT_ENV, REGENT_AUTOPILOT_PLUGIN_DIR when set. Never a secret:
# the tick reads those from the env file.
#
# With --all (any directory): one job for every project of the projects file (projects.sh) — <id> `all`, the job runs
# `autopilot.sh tick --all` with no working directory, its output in <autopilot home>/schedule-all.log, and
# REGENT_AUTOPILOT_PROJECTS in its environment when set; install warns about a single project's job still installed.
#
# systemd takes the project and log paths as written (spaces fine); on Linux print and install refuse a path with a
# newline, " or \, or with white space at its end (exit 2). The crontab line escapes % as \%.
#
# Functions:
#   schedule_os                 macos | linux | windows | other (REGENT_AUTOPILOT_UNAME overrides `uname -s`, tests)
#   cmd_schedule print|install|remove [--every MIN] [--all]
#                                print: the files and the commands for this OS · install / remove: macOS, Linux
# Environment: REGENT_AUTOPILOT_UNAME — replaces `uname -s` (tests); REGENT_AUTOPILOT_UID — replaces `id -u` (tests).
# Exit codes: 0 done · 1 the scheduler command failed · 2 usage, config error, or an OS without install

SCHEDULE_EVERY_DEFAULT=15

schedule_os() {
  case "${REGENT_AUTOPILOT_UNAME:-$(uname -s)}" in
    Darwin) echo macos ;;
    Linux) echo linux ;;
    MINGW*|MSYS*|CYGWIN*) echo windows ;;
    *) echo other ;;
  esac
}

# _sched_vars <every>: SCH_* for this project
_sched_vars() {
  local id
  SCH_EVERY=$1
  SCH_PROJECT=$(pwd)
  SCH_STATE=$(project_dir)
  id=$(basename "$SCH_STATE" | LC_ALL=C tr -c 'A-Za-z0-9.\n-' '-')
  SCH_ID=$id
  SCH_BASH=$BASH
  SCH_SCRIPT="$HERE/autopilot.sh"
  SCH_LOG="$SCH_STATE/schedule.log"
  SCH_LABEL="com.regent.autopilot.$id"
  SCH_PLIST="$HOME/Library/LaunchAgents/$SCH_LABEL.plist"
  SCH_UNIT="regent-autopilot-$id"
  SCH_UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  SCH_UID=${REGENT_AUTOPILOT_UID:-$(id -u)}
  SCH_ARGS=tick; SCH_WHERE="in $SCH_PROJECT"
}

# _sched_vars_all <every>: SCH_* of the one job of tick --all — no project, no WorkingDirectory
_sched_vars_all() {
  _sched_vars "$1"
  SCH_PROJECT=""; SCH_STATE=$AP_HOME; SCH_ID=all; SCH_LOG="$AP_HOME/schedule-all.log"
  SCH_LABEL=com.regent.autopilot.all; SCH_PLIST="$HOME/Library/LaunchAgents/$SCH_LABEL.plist"; SCH_UNIT=regent-autopilot-all
  SCH_ARGS="tick --all"; SCH_WHERE="for the projects in $PROJECTS_FILE"
}

# the environment of the job: NAME=value lines
_sched_env() {
  local v
  printf 'PATH=%s\n' "$PATH"
  for v in REGENT_AUTOPILOT_HOME REGENT_AUTOPILOT_ENV REGENT_AUTOPILOT_PLUGIN_DIR REGENT_AUTOPILOT_PROJECTS; do
    [ -z "${!v:-}" ] || printf '%s=%s\n' "$v" "${!v}"
  done
}

_xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
# systemd, a value in double quotes (Environment=, the ExecStart= words; systemd.syntax(7) "Quoting"):
# % → %%, \ → \\, " → \"; with `exec` (ExecStart=, which expands $) also $ → $$
_sd_q() {
  if [ "${2:-}" = exec ]; then
    printf '%s' "$1" | sed -e 's/%/%%/g' -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\$/$$/g'
  else
    printf '%s' "$1" | sed -e 's/%/%%/g' -e 's/\\/\\\\/g' -e 's/"/\\"/g'
  fi
}
# systemd, a path as written (WorkingDirectory=, append:): % → %% only, unquoted — a space needs no escape
_sd_path() { printf '%s' "$1" | sed -e 's/%/%%/g'; }
# a path systemd cannot take safely: a newline, ", \, or white space at its end (nothing documents how it reads them)
_sd_path_unsafe() {
  case "$1" in *'"'*|*\\*|*$'\n'*|*[[:space:]]) return 0 ;; esac
  return 1
}
# single-quoted for sh
_sq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

_sched_plist() {
  local line
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$(_xml "$SCH_LABEL")</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(_xml "$SCH_BASH")</string>
    <string>$(_xml "$SCH_SCRIPT")</string>
$(for a in $SCH_ARGS; do printf '    <string>%s</string>\n' "$a"; done)
  </array>
$([ -z "$SCH_PROJECT" ] || printf '  <key>WorkingDirectory</key>\n  <string>%s</string>' "$(_xml "$SCH_PROJECT")")
  <key>StartInterval</key>
  <integer>$((SCH_EVERY * 60))</integer>
  <key>StandardOutPath</key>
  <string>$(_xml "$SCH_LOG")</string>
  <key>StandardErrorPath</key>
  <string>$(_xml "$SCH_LOG")</string>
  <key>EnvironmentVariables</key>
  <dict>
EOF
  _sched_env | while IFS= read -r line; do
    printf '    <key>%s</key>\n    <string>%s</string>\n' "${line%%=*}" "$(_xml "${line#*=}")"
  done
  cat <<EOF
  </dict>
</dict>
</plist>
EOF
}

_sched_service() {
  local line
  echo "[Unit]"
  echo "Description=Regent autopilot tick ($SCH_ID)"
  echo
  echo "[Service]"
  echo "Type=oneshot"
  [ -z "$SCH_PROJECT" ] || echo "WorkingDirectory=$(_sd_path "$SCH_PROJECT")"
  _sched_env | while IFS= read -r line; do echo "Environment=\"$(_sd_q "$line")\""; done
  echo "ExecStart=\"$(_sd_q "$SCH_BASH" exec)\" \"$(_sd_q "$SCH_SCRIPT" exec)\" $SCH_ARGS"
  echo "StandardOutput=append:$(_sd_path "$SCH_LOG")"
  echo "StandardError=append:$(_sd_path "$SCH_LOG")"
  # exit 10/11/12 are a tick's normal answers, 3 a parked step — none is a unit failure
  echo "SuccessExitStatus=3 10 11 12"
}

_sched_timer() {
  echo "[Unit]"
  echo "Description=Regent autopilot tick every $SCH_EVERY min ($SCH_ID)"
  echo
  echo "[Timer]"
  echo "OnActiveSec=1min"
  echo "OnUnitActiveSec=${SCH_EVERY}min"
  echo "AccuracySec=1min"
  echo "Unit=$SCH_UNIT.service"
  echo
  echo "[Install]"
  echo "WantedBy=timers.target"
}

_sched_cron() {
  local when
  if [ "$SCH_EVERY" -lt 60 ]; then when="*/$SCH_EVERY * * * *"
  elif [ "$SCH_EVERY" -eq 1440 ]; then when="0 0 * * *"
  elif [ $((SCH_EVERY % 60)) -eq 0 ]; then when="0 */$((SCH_EVERY / 60)) * * *"
  else echo "# cron cannot run a job every $SCH_EVERY minutes; use a divisor of 60 or whole hours"; return 0; fi
  # cron turns an unescaped % of the command into a newline: \% everywhere
  printf '%s %sPATH=%s %s %s %s >> %s 2>&1\n' "$when" "$([ -z "$SCH_PROJECT" ] || printf 'cd %s && ' "$(_sq "$SCH_PROJECT")")" "$(_sq "$PATH")" \
    "$(_sq "$SCH_BASH")" "$(_sq "$SCH_SCRIPT")" "$SCH_ARGS" "$(_sq "$SCH_LOG")" | sed 's/%/\\%/g'
}

_sched_schtasks() {
  local bash_w=$SCH_BASH
  command -v cygpath >/dev/null 2>&1 && bash_w=$(cygpath -w "$SCH_BASH")
  printf 'schtasks /Create /F /SC MINUTE /MO %s /TN "Regent autopilot %s" /TR "\\"%s\\" -lc \\"%sbash %s %s >> %s 2>&1\\""\n' \
    "$SCH_EVERY" "$SCH_ID" "$bash_w" "$([ -z "$SCH_PROJECT" ] || printf 'cd %s && ' "$(_sq "$SCH_PROJECT")")" "$(_sq "$SCH_SCRIPT")" "$SCH_ARGS" "$(_sq "$SCH_LOG")"
}

_sched_print() {
  case "$(schedule_os)" in
    macos)
      echo "# launchd agent: $SCH_PLIST"
      _sched_plist
      echo "# load it (autopilot.sh schedule install does all of this):"
      echo "mkdir -p $(_sq "$(dirname "$SCH_PLIST")") $(_sq "$SCH_STATE")"
      echo "launchctl bootstrap gui/$SCH_UID $(_sq "$SCH_PLIST")"
      echo "# remove: launchctl bootout gui/$SCH_UID/$SCH_LABEL && rm $(_sq "$SCH_PLIST")"
      echo "# the Mac must be awake for a tick: caffeinate -s (on power), or run autopilot on a server" ;;
    linux)
      echo "# systemd user service: $SCH_UNIT_DIR/$SCH_UNIT.service"
      _sched_service
      echo "# systemd user timer: $SCH_UNIT_DIR/$SCH_UNIT.timer"
      _sched_timer
      echo "# load it (autopilot.sh schedule install does all of this):"
      echo "mkdir -p $(_sq "$SCH_STATE")"
      echo "systemctl --user daemon-reload"
      echo "systemctl --user enable --now $SCH_UNIT.timer"
      echo "# without a login session (a server): loginctl enable-linger ${USER:-\$USER}"
      echo "# remove: systemctl --user disable --now $SCH_UNIT.timer, then delete both files and daemon-reload"
      echo "# alternative — a crontab line (crontab -e):"
      _sched_cron ;;
    windows)
      echo "# Windows (Git Bash): run in cmd.exe — schedule install is not available on Windows"
      _sched_schtasks
      echo "# remove: schtasks /Delete /F /TN \"Regent autopilot $SCH_ID\""
      echo "# the Bash sandbox does not run on native Windows — run autopilot in WSL2 (docs/autopilot.md#isolation)" ;;
    *)
      echo "# ${REGENT_AUTOPILOT_UNAME:-$(uname -s)}: no launchd or systemd unit — a crontab line (crontab -e):"
      _sched_cron ;;
  esac
}

# _sched_write <file> <function>: the function's output into the file, temp file + mv
_sched_write() {
  mkdir -p "$(dirname "$1")" || return 1
  "$2" > "$1.tmp.$$" && mv "$1.tmp.$$" "$1"
}

_sched_install() {
  mkdir -p "$SCH_STATE" || { echo "ERROR cannot create $SCH_STATE"; return 2; }
  case "$(schedule_os)" in
    macos)
      if [ -f "$SCH_PLIST" ]; then
        launchctl bootout "gui/$SCH_UID/$SCH_LABEL" >/dev/null 2>&1
        echo "INFO replaced the installed job $SCH_LABEL"
      fi
      _sched_write "$SCH_PLIST" _sched_plist || { echo "ERROR cannot write $SCH_PLIST"; return 1; }
      if ! launchctl bootstrap "gui/$SCH_UID" "$SCH_PLIST"; then
        echo "ERROR launchctl bootstrap gui/$SCH_UID $SCH_PLIST failed"; return 1
      fi
      echo "OK launchd agent $SCH_LABEL: $SCH_ARGS every $SCH_EVERY min $SCH_WHERE"
      echo "INFO $SCH_PLIST · output in $SCH_LOG · the Mac must be awake (caffeinate -s on power)" ;;
    linux)
      command -v systemctl >/dev/null 2>&1 || {
        echo "ERROR no systemctl — add the crontab line of 'autopilot.sh schedule print' by hand"; return 2; }
      _sched_write "$SCH_UNIT_DIR/$SCH_UNIT.service" _sched_service || { echo "ERROR cannot write $SCH_UNIT_DIR"; return 1; }
      _sched_write "$SCH_UNIT_DIR/$SCH_UNIT.timer" _sched_timer || { echo "ERROR cannot write $SCH_UNIT_DIR"; return 1; }
      systemctl --user daemon-reload || { echo "ERROR systemctl --user daemon-reload failed"; return 1; }
      systemctl --user enable --now "$SCH_UNIT.timer" || { echo "ERROR systemctl --user enable --now $SCH_UNIT.timer failed"; return 1; }
      echo "OK systemd timer $SCH_UNIT.timer: $SCH_ARGS every $SCH_EVERY min $SCH_WHERE"
      echo "INFO $SCH_UNIT_DIR/$SCH_UNIT.{service,timer} · output in $SCH_LOG · without a login session: loginctl enable-linger" ;;
    windows)
      echo "ERROR schedule install is not available on Windows — run the schtasks command of 'autopilot.sh schedule print'"
      return 2 ;;
    *)
      echo "ERROR schedule install supports macOS (launchd) and Linux (systemd) — add the crontab line of 'autopilot.sh schedule print'"
      return 2 ;;
  esac
  [ -n "$SCH_PROJECT" ] || { _sched_others; return 0; }
  [ "$CFG_ENABLED" = true ] || echo "INFO enabled = false in $CONFIG_FILE — every tick exits 11 until you set it"
  return 0
}

_sched_remove() {
  local f found=0
  case "$(schedule_os)" in
    macos)
      if [ -f "$SCH_PLIST" ]; then
        found=1
        launchctl bootout "gui/$SCH_UID/$SCH_LABEL" >/dev/null 2>&1
        rm -f "$SCH_PLIST" || { echo "ERROR cannot remove $SCH_PLIST"; return 1; }
      fi ;;
    linux)
      for f in "$SCH_UNIT_DIR/$SCH_UNIT.timer" "$SCH_UNIT_DIR/$SCH_UNIT.service"; do [ -f "$f" ] && found=1; done
      if [ "$found" = 1 ]; then
        systemctl --user disable --now "$SCH_UNIT.timer" >/dev/null 2>&1
        rm -f "$SCH_UNIT_DIR/$SCH_UNIT.timer" "$SCH_UNIT_DIR/$SCH_UNIT.service" || { echo "ERROR cannot remove the units"; return 1; }
        systemctl --user daemon-reload >/dev/null 2>&1
      fi ;;
    windows) echo "ERROR schedule remove is not available on Windows: schtasks /Delete /F /TN \"Regent autopilot $SCH_ID\""; return 2 ;;
    *) echo "ERROR schedule remove supports macOS and Linux — remove the crontab line by hand"; return 2 ;;
  esac
  if [ "$found" = 1 ]; then echo "OK removed the autopilot job $SCH_WHERE"
  else echo "INFO no autopilot job installed $SCH_WHERE"; fi
  return 0
}

# _sched_others: after schedule install --all, a WARN per job of a single project still installed (its project would
# tick twice)
_sched_others() {
  local f
  case "$(schedule_os)" in
    macos) for f in "$HOME"/Library/LaunchAgents/com.regent.autopilot.*.plist; do
             [ -f "$f" ] && [ "$f" != "$SCH_PLIST" ] && echo "WARN  a job of a single project is installed too: $f — run schedule remove in its project"
           done ;;
    linux) for f in "$SCH_UNIT_DIR"/regent-autopilot-*.timer; do
             [ -f "$f" ] && [ "$f" != "$SCH_UNIT_DIR/$SCH_UNIT.timer" ] && echo "WARN  a job of a single project is installed too: $f — run schedule remove in its project"
           done ;;
  esac
  return 0
}

# _sched_loop: the job without a scheduler — for a container or a machine with neither launchd nor systemd. Runs
# SCH_ARGS every SCH_EVERY minutes in the foreground, the output appended to SCH_LOG as the OS job's; start it detached
# (setsid nohup … &) or as a container's command. REGENT_AUTOPILOT_LOOP_MAX (tests): stop after that many ticks
_sched_loop() {
  local n=0 max=${REGENT_AUTOPILOT_LOOP_MAX:-0}
  mkdir -p "${SCH_LOG%/*}" || return 1
  echo "loop: $SCH_ARGS every $SCH_EVERY min $SCH_WHERE — output to $SCH_LOG; stop: kill $$ (autopilot.sh stop pauses the ticks)"
  trap 'exit 0' TERM INT
  while :; do
    { echo "--- $(date '+%Y-%m-%dT%H:%M:%S') $SCH_ARGS"; "$SCH_BASH" "$SCH_SCRIPT" $SCH_ARGS; echo "exit $?"; } >> "$SCH_LOG" 2>&1
    n=$((n + 1))
    [ "$max" -gt 0 ] && [ "$n" -ge "$max" ] && return 0
    sleep $((SCH_EVERY * 60))
  done
}

# cmd_schedule print|install|remove|loop [--every MIN] [--all]
cmd_schedule() {
  local action=${1:-} every=$SCHEDULE_EVERY_DEFAULT all=0
  case "$action" in print|install|remove|loop) shift ;; *) usage ;; esac
  while [ $# -gt 0 ]; do
    case "$1" in
      --every) [ $# -ge 2 ] || usage; every=$2; shift 2 ;;
      --all) all=1; shift ;;
      *) usage ;;
    esac
  done
  case "$every" in ''|*[!0-9]*) echo "ERROR --every takes whole minutes, 1-1440"; exit 2 ;; esac
  every=$((10#$every))
  if [ "$every" -lt 1 ] || [ "$every" -gt 1440 ]; then echo "ERROR --every takes whole minutes, 1-1440"; exit 2; fi
  if [ "$all" = 1 ]; then
    # one job for every project of the projects file (projects.sh); remove needs no valid file
    [ "$action" = remove ] || projects_load || exit 2
    _sched_vars_all "$every"
  else
    [ -f "$CONFIG_FILE" ] || { echo "ERROR no $CONFIG_FILE here — run schedule in the project root"; exit 2; }
    config_load || exit 2
    _sched_vars "$every"
  fi
  # systemd's quoting limits concern the units only: loop writes none
  if [ "$action" != remove ] && [ "$action" != loop ] && [ "$(schedule_os)" = linux ]; then
    for p in "$SCH_PROJECT" "$SCH_LOG"; do
      [ -z "$p" ] || ! _sd_path_unsafe "$p" || { echo "ERROR systemd cannot take the path '$p' safely — move it"; exit 2; }
    done
  fi
  case "$action" in
    print) _sched_print ;;
    install) _sched_install; exit $? ;;
    remove) _sched_remove; exit $? ;;
    loop) _sched_loop; exit $? ;;
  esac
}
