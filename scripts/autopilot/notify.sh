#!/usr/bin/env bash
# notify.sh — tell a person that an issue just parked (docs/autopilot.md#notifications).
#
# Sourced by scripts/autopilot.sh (not run on its own). attn_park (attention.sh) calls notify_park for a park that is
# new to human.tsv — a (kind, issue) pair it did not have, so a park that stays parked, a refresh of the snapshot and an
# issue first seen in the tracker's list never notify; shadow mode and select --print never reach it.
#
#   notify_command            the command in force: REGENT_NOTIFY_COMMAND (the environment or the env file — the file is
#                             local, the conf is committed) wins over notify.command of ai/autopilot.conf; empty → off
#   notify_park <key> <kind> <step> <reason> <url>
#                             runs `bash -c "<the command>" regent-notify <key> <step> <kind> <reason> <url>`: the issue's
#                             text only as arguments ($1..$5) and in the environment (REGENT_NOTIFY_KEY, _STEP, _OUTCOME
#                             (= kind), _REASON, _URL, _TODO, _PROJECT, _HOST), never inside the command text; through
#                             _noenv (the runner's secrets and the Claude login are not passed on); in the project root,
#                             stdin /dev/null, stdout and stderr discarded (never logged); ended after
#                             REGENT_NOTIFY_TIMEOUT seconds (default 30) by a watchdog that needs no `timeout` command.
#                             ticks.log gets `NOTIFY <key> <kind> ok|failed exit=<n>|timeout`, stdout a WARN on a failure.
#                             Always returns 0: a notification never changes a tick.

# notify_command: the command in force
notify_command() { printf '%s' "${REGENT_NOTIFY_COMMAND:-${CFG_NOTIFY_COMMAND:-}}"; }

# notify_source: where notify_command comes from — conf | env
notify_source() { if [ -n "${REGENT_NOTIFY_COMMAND:-}" ]; then echo env; else echo conf; fi; }

# _notify_stop <job pid> <pid file> <1 when the command has a process group of its own>: ends the notification — its whole
# group, else its process and (pkill permitting) that process's children
_notify_stop() {
  local p=""
  [ -z "$2" ] || p=$(cat "$2" 2>/dev/null)
  if [ -n "$p" ] && [ "$3" = 1 ]; then
    kill -TERM -- "-$p" 2>/dev/null
  else
    p=${p:-$1}
    command -v pkill >/dev/null 2>&1 && pkill -TERM -P "$p" 2>/dev/null
    kill -TERM "$p" 2>/dev/null
  fi
  return 0
}

notify_park() {
  local key=${1:-} kind=${2:-} step=${3:-} reason=${4:-} url=${5:-} cmd secs pid wd rc=0 res why pf="" grp=0 sc
  local -a run
  cmd=$(notify_command)
  cmd=${cmd#"${cmd%%[![:space:]]*}"}; cmd=${cmd%"${cmd##*[![:space:]]}"}
  [ -n "$cmd" ] || return 0
  shadow_on && return 0
  secs=${REGENT_NOTIFY_TIMEOUT:-30}
  case "$secs" in ''|*[!0-9]*|0) secs=30 ;; esac
  # a program alone (one word, no shell syntax; ~/ is the home) is run as it is; anything else is a snippet for bash -c.
  # Either way the issue is the five arguments key, step, kind, reason, url — never part of the text
  case "$cmd" in
    *[[:space:]\;\&\|\<\>\(\)\$\`\"\'\\\*\?\{\}\#=]*|"~"|"~"[!/]*) run=(bash -c "$cmd" regent-notify) ;;
    "~/"*) run=("$HOME/${cmd#\~/}") ;;
    *) run=("$cmd") ;;
  esac
  # a process group of its own (setsid) lets the watchdog end the grandchildren too; its pid file says the group
  pf=$(mktemp "${TMPDIR:-/tmp}/regent-notify.XXXXXX" 2>/dev/null) || pf=""
  sc=(); [ -z "$pf" ] || { sc=(sh -c 'echo $$ > "$1"; shift; exec "$@"' regent-notify "$pf"); command -v setsid >/dev/null 2>&1 && { sc=(setsid "${sc[@]}"); grp=1; }; }
  # the command runs in the background with nothing attached, a watchdog beside it ends it at the time limit. In a
  # subshell without an EXIT trap: a watchdog killed before it set its TERM trap cannot run the tick's (lock, TICK_TMP)
  (
    _noenv ${sc[@]+"${sc[@]}"} env "REGENT_NOTIFY_KEY=$key" "REGENT_NOTIFY_STEP=$step" "REGENT_NOTIFY_OUTCOME=$kind" \
      "REGENT_NOTIFY_REASON=$reason" "REGENT_NOTIFY_URL=$url" "REGENT_NOTIFY_TODO=${ATTN_TODO:--}" \
      "REGENT_NOTIFY_PROJECT=$(basename "$(pwd)")" "REGENT_NOTIFY_HOST=${AP_HOST:-host}" \
      "${run[@]}" "$key" "$step" "$kind" "$reason" "$url" < /dev/null > /dev/null 2>&1 &
    pid=$!
    (
      trap 'kill "$s" 2>/dev/null; exit 0' TERM
      sleep "$secs" & s=$!
      wait "$s"
      _notify_stop "$pid" "$pf" "$grp"
    ) < /dev/null > /dev/null 2>&1 &
    wd=$!
    rc=0; wait "$pid" 2>/dev/null || rc=$?
    kill -TERM "$wd" 2>/dev/null
    wait "$wd" 2>/dev/null
    exit "$rc"
  ) || rc=$?
  [ -z "$pf" ] || rm -f "$pf"
  if [ "$rc" -eq 0 ]; then res=ok
  elif [ "$rc" -eq 143 ]; then res=timeout
  else res="failed exit=$rc"; fi
  _log_line "NOTIFY $key $kind $res"
  if [ "$rc" -ne 0 ]; then
    why="exit $rc"; [ "$res" != timeout ] || why="no end within ${secs}s"
    echo "WARN  notify.command failed for $key ($why) — the park stands; run the command by hand with its arguments to see why"
  fi
  return 0
}
