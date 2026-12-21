#!/usr/bin/env bash
# Tests for autopilot's Blocked by lines (docs/autopilot.md#dependencies-between-issues): runnable, blocked, a blocker
# closed, an unknown blocker, a cycle, a self-reference, the key formats (#12, 12, GROUP-12, URLs; Trello short links),
# the text after the list, the show cache by `updated`, one state call per blocker and tick, shadow mode.
# A stateful fake `curl` first on PATH serves a GitLab tracker from a JSON state file; a local bare repo is origin.
# No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-blocked.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
QUEUE_SH="$HERE/../autopilot/queue.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-blocked-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-blocked.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC LC_ALL=C
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"

# ------------------------------------------------------------------ fake tracker (curl)
# State $FAKE_STATE: {clock, issues: [{key, title, body, author, labels, created, updated, state}], comments: [...],
# mrs: []}. Log: `CALL <method> <url>`.
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
method=GET out=/dev/stdout w="" data=""
while [ $# -gt 0 ]; do
  case "$1" in -X) method=$2; shift ;; -o) out=$2; shift ;; -w) w=$2; shift ;; --data-binary) data=${2#@}; shift ;; esac
  shift
done
url=""
while IFS= read -r line; do case "$line" in url*) url=${line#*= \"}; url=${url%\"} ;; esac; done
S=$FAKE_STATE
echo "CALL $method $url" >> "$FAKE_LOG"
[ -n "$data" ] || data=/dev/null
path=${url%%\?*}; query=""; case "$url" in *\?*) query=${url#*\?} ;; esac
qp() { printf '&%s&' "$query" | sed -n "s/.*&$1=\([^&]*\)&.*/\1/p"; }
page=$(qp page); [ -n "$page" ] || page=1
upd() { jq "$@" "$S" > "$S.tmp" && mv "$S.tmp" "$S"; }
status=200; body=""
GL='https://git\.example\.com/api/v4/projects/acme%2Fapp'
if [ "$method" = GET ] && [[ $path =~ ^$GL/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | select(.state == "open") | {iid: (.key | tonumber), state: "opened", title, description: .body,
              author: {username: .author}, created_at: .created, updated_at: (.updated // .created), labels}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '.issues[] | select(.key == $k) | {iid: (.key | tonumber), title, description: .body,
          state: (if .state == "open" then "opened" else "closed" end)}' "$S")
  [ -n "$body" ] || { status=404; body='{"message":"404 Not found"}'; }
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)/notes$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {author: {username: .author}, created_at: .created, body, system: false}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GL/merge_requests$ ]]; then body='[]'
else
  status=404; body='{"message":"Not Found"}'; echo "UNMATCHED $method $url" >> "$FAKE_LOG"
fi
printf '%s' "$body" > "$out"
[ -n "$w" ] && printf '%s' "$status"
[ "$status" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"
printf '#!/bin/bash\necho "claude must not run in this test" >&2\nexit 1\n' > "$T/bin/claude"; chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"
  : > "$LOG"
  printf '{"clock":0,"issues":[],"comments":[],"mrs":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/ai/docs"; echo "# Architecture" > "$P/ai/docs/architecture.md"; echo demo > "$P/README.md"
  git -C "$P" add -f README.md ai/docs/architecture.md; git -C "$P" commit -q -m init; git -C "$P" push -q origin master 2>/dev/null
  set -- "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = acme/app" "$@"
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "autonomy = mr" "mode = shadow" "schedule.window = 00:00-00:00" "allowed_authors = alice" \
      "budget.five_hour_usd = 100" "triage = off" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/ai/autopilot.conf"
  PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
  mkdir -p "$H"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
}
SN=0
jqs() { jq "$@" "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; }
# issue <key> <body> [labels json] [state] [created]
issue() {
  jqs --arg k "$1" --arg b "$2" --argjson l "${3:-[\"regent\"]}" --arg st "${4:-open}" --arg c "${5:-2026-11-1${1: -1}T10:00:00Z}" \
    '.issues += [{key: $k, author: "alice", labels: $l, created: $c, updated: $c, title: "Issue \($k)", body: $b, state: $st}]'
}
calls_to() { grep -c "CALL GET https://git.example.com/api/v4/projects/acme%2Fapp/issues/$1\$" "$LOG" | tr -d ' '; }

tick() {
  : > "$LOG"
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET \
    FAKE_STATE="$STATE" FAKE_LOG="$LOG" "$@" "$BASH" "$AP" tick 2>&1)
  code=$?
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }

# parse <tracker> <body>: blk_parse of an issue text (title line, blank, body) — the keys, comma-joined
parse() {
  out=$(printf 'Title\n\n%s\n' "$2" | CFG_TRACKER=$1 "$BASH" -c '. "$1"; blk_parse' _ "$QUEUE_SH" | paste -sd, -)
}

# ================================================================== the parser: key formats
name="parse: #12, 12, GROUP-12 and a GitLab / GitHub URL (the last path segment) on GitHub and GitLab"
parse gitlab 'Blocked by: #12, 13 GROUP-14, https://git.example.com/acme/app/-/issues/15#note_1, <https://github.com/acme/app/issues/16>'
expect_eq "$out" "12,13,14,15,16"
parse github 'Blocked by: acme/app#21'
expect_eq "$out" "21"
name="parse: case-insensitive, Depends on:, markdown around the label, several lines, duplicates once"
parse gitlab '**BLOCKED BY:** #3
- depends on: #4, #3
> Depends On: 5.'
expect_eq "$out" "3,4,5"
name="parse: the text after the list is ignored (the first word that is not a key ends it)"
parse gitlab 'Blocked by: #7 (the API first), #8'
expect_eq "$out" "7"
parse gitlab 'Blocked by: #7 and #8'
expect_eq "$out" "7"
parse gitlab 'Blocked by: none'
expect_eq "$out" ""
name="parse: only a line that starts with the label counts; the title line does not"
out=$(printf 'Blocked by: #1\n\nThis is not blocked by: #2\nSee also: #3\n' | CFG_TRACKER=gitlab "$BASH" -c '. "$1"; blk_parse' _ "$QUEUE_SH" | paste -sd, -)
expect_eq "$out" ""
name="parse: Trello — a short link or a card URL (the link after /c/); a number or GROUP-12 is not a Trello key"
parse trello 'Blocked by: AbCd1234, https://trello.com/c/XyZw9876/12-some-card'
expect_eq "$out" "AbCd1234,XyZw9876"
parse trello 'Blocked by: 12'
expect_eq "$out" ""
parse trello 'Blocked by: GROUP-12'
expect_eq "$out" ""
name="parse: Jira — a key in any case (upper-cased) or a …/browse/<KEY> URL; #12 and a bare number are not Jira keys"
parse jira 'Blocked by: PROJ-12, https://acme.atlassian.net/browse/OPS-3'
expect_eq "$out" "PROJ-12,OPS-3"
parse jira 'Depends on: proj-7.'
expect_eq "$out" "PROJ-7"
parse jira 'Blocked by: #12'
expect_eq "$out" ""
parse jira 'Blocked by: 12'
expect_eq "$out" ""
parse jira 'Blocked by: https://acme.atlassian.net/jira/software/projects/PROJ/boards/1'
expect_eq "$out" ""
parse jira 'Blocked by: PROJ-0'
expect_eq "$out" ""

# ================================================================== the queue
name="runnable: an issue without Blocked by lines is picked; a show per candidate, cached by updated"
fresh
issue 1 "Please add ping"
tick
expect_code 0
expect_has "PICK 1 propose"
expect_eq "$(calls_to 1)" 1
name="… the next tick: updated unchanged → no show call"
jqs '.issues[0].labels = ["regent", "x"]'
rm -rf "$H/shadow"; tick
expect_eq "$(calls_to 1)" 0
name="… updated changed → show again"
jqs '.issues[0].updated = "2026-11-15T10:00:00Z" | .issues[0].body = "Blocked by: #9"'
rm -rf "$H/shadow"; tick
expect_eq "$(calls_to 1)" 1
expect_has "SKIP 1 blocked-unknown (9 does not exist)"

name="blocked: the blocker is open in the list → SKIP blocked by, no state call; the blocker itself is picked"
fresh
issue 1 "First"
issue 2 "Blocked by: #1"
tick
expect_code 0
expect_has "SKIP 2 blocked by 1"
expect_has "PICK 1 propose"
expect_eq "$(calls_to 1)" 1

name="blocked: an open blocker without the opt-in label → state call → blocked; two issues share one state call"
fresh
issue 5 "not opted in" '["other"]'
issue 2 "Depends on: #5"
issue 3 "Blocked by: #5"
tick
expect_code 10
expect_has "SKIP 2 blocked by 5"
expect_has "SKIP 3 blocked by 5"
expect_eq "$(calls_to 5)" 1

name="blocker closed → runnable"
fresh
issue 5 "done" '["regent"]' closed
issue 2 "Blocked by: #5"
tick
expect_code 0
expect_has "PICK 2 propose"

name="two blockers: one closed, one open → blocked by the open one only"
fresh
issue 5 "done" '["regent"]' closed
issue 6 "open" '["other"]'
issue 2 "Blocked by: #5, #6"
tick
expect_has "SKIP 2 blocked by 6"

name="unknown: a blocker that does not exist → blocked-unknown, no comment, no label"
fresh "mode = live"
issue 2 "Blocked by: #99"
tick
expect_code 10
expect_has "SKIP 2 blocked-unknown (99 does not exist)"
grep -q 'CALL \(PUT\|POST\)' "$LOG" && bad "a tracker write" || ok

name="self-reference → blocked-unknown"
fresh
issue 2 "Blocked by: #2"
tick
expect_has "SKIP 2 blocked-unknown (blocked by itself)"

name="a cycle among the listed issues → blocked-unknown for each; an issue outside it is picked"
fresh
issue 3 "Blocked by: #4"
issue 4 "Blocked by: GROUP-3"
issue 1 "free"
tick
expect_code 0
expect_has "SKIP 3 blocked-unknown (a cycle of Blocked by lines)"
expect_has "SKIP 4 blocked-unknown (a cycle of Blocked by lines)"
expect_has "PICK 1 propose"

name="a longer cycle 2 → 3 → 4 → 2"
fresh
issue 2 "Blocked by: #3"
issue 3 "Blocked by: #4"
issue 4 "Blocked by: #2"
tick
expect_code 10
expect_has "SKIP 2 blocked-unknown (a cycle"
expect_has "SKIP 4 blocked-unknown (a cycle"

name="a failed state call: the issue waits (fail closed), the tick goes on"
fresh
issue 2 "Blocked by: #7"
jqs '.issues += [{key: "1", author: "alice", labels: ["regent"], created: "2026-11-01T10:00:00Z", title: "free", body: "x", state: "open"}]'
sed -i.bak 's#^elif \[ "$method" = GET \] && \[\[ $path =~ ^$GL/issues/(\[0-9\]+)$ \]\]; then#elif [ "$method" = GET ] \&\& [[ $path =~ ^$GL/issues/7$ ]]; then status=500; body="{}"\n&#' "$T/bin/curl"
tick
expect_has "SKIP 2 blocked (the state of 7 could not be read)"
expect_has "PICK 1 propose"
mv "$T/bin/curl.bak" "$T/bin/curl"; chmod +x "$T/bin/curl"

name="an issue in flight with a new Blocked by line waits too; the live mode writes nothing for it"
fresh "mode = live"
issue 2 "Blocked by: #1"
issue 1 "the blocker, already in review" '["regent", "regent-review"]'
mkdir -p "$PD/wt"
git -C "$P" worktree add -q -b regent/2-issue-2 "$PD/wt/2-issue-2" master 2>/dev/null
tick
expect_code 10
expect_has "SKIP 2 blocked by 1"
grep -q 'CALL \(PUT\|POST\)' "$LOG" && bad "a tracker write" || ok

echo "autopilot-blocked.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
