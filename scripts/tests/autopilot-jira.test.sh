#!/usr/bin/env bash
# Tests for the autopilot Jira tracker adapter (scripts/autopilot/tracker-jira.sh) — Jira Cloud (REST v3, ADF bodies)
# and Data Center (REST v2, plain strings): auth on curl's stdin, config, the two search pagings, UTC times, ADF to text
# and back, the Blocked-by line of show, labels in one PUT with the status move (status.*), comment, create, whoami, the
# MR verbs without a call, and tracker-lib's opt-in 429 retry. A fake `curl` first on PATH (the one of
# autopilot-trackers.test.sh plus `-D <file>`, a headers fixture per map line and a map line that answers once) and a
# fake `sleep` that only logs its seconds. No network, no real Jira.
# Usage: bash scripts/tests/autopilot-jira.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
TRK="$HERE/../autopilot"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-jira-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
P="$T/proj"
FX="$T/fx"
LOG="$T/curl.log"
TOKEN="tok-SECRET-4242"
EMAIL="bot-SECRET@example.com"
BASIC=$(printf '%s:%s' "$EMAIL" "$TOKEN" | base64 | tr -d '\n')
pass=0
fail=0
name=""
out=""
errout=""
code=0
export LC_ALL=C

command -v jq >/dev/null 2>&1 || { echo "autopilot-jira.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

mkdir -p "$P/ai/docs" "$T/bin" "$FX"

# fake curl: reads the curl config from stdin (url, header), -X, -o, -w, -H, -D, --data-binary @file; the map
# $FAKE_MAP has lines `METHOD <TAB> url glob <TAB> status <TAB> fixture <TAB> headers fixture or - <TAB> once or -`;
# the first match answers (a `once` line only one call), none → 404. -D gets the headers fixture, else a status line.
# Logs `CALL <method> <url>`, `HEADER <h>`, `ARGV <args>`, `DATA <n>` (the body is kept in $LOG.data.<n>).
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
method=GET out=/dev/stdout wfmt="" data="" dump="" argv="$*"
headers=()
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    -o) out=$2; shift ;;
    -w) wfmt=$2; shift ;;
    -D) dump=$2; shift ;;
    -H) headers+=("$1 $2"); shift ;;
    --data-binary) data=${2#@}; shift ;;
    --config) shift ;;
    --max-time) shift ;;
  esac
  shift
done
url=""
while IFS= read -r line; do
  key=${line%% =*}; val=${line#*= \"}; val=${val%\"}
  val=$(printf '%s' "$val" | sed -e 's/\\"/"/g' -e 's/\\\\/\\/g')
  case "$key" in
    url) url=$val ;;
    header) headers+=("$val") ;;
  esac
done
{
  echo "CALL $method $url"
  for h in "${headers[@]}"; do echo "HEADER $h"; done
  echo "ARGV $argv"
} >> "$FAKE_LOG"
if [ -n "$data" ]; then
  n=$(grep -c '^DATA ' "$FAKE_LOG")
  cp "$data" "$FAKE_LOG.data.$n"
  echo "DATA $n" >> "$FAKE_LOG"
fi
status=404 fixture="" hfx="-" ln=0
while IFS="$(printf '\t')" read -r m pat st fx hf once; do
  ln=$((ln + 1))
  [ "$m" = "$method" ] || continue
  case "$url" in $pat) ;; *) continue ;; esac
  if [ "${once:-}" = once ]; then
    grep -qx "$ln" "$FAKE_LOG.used" 2>/dev/null && continue
    echo "$ln" >> "$FAKE_LOG.used"
  fi
  status=$st; fixture=$fx; hfx=${hf:--}; break
done < "$FAKE_MAP"
if [ -n "$dump" ]; then
  if [ "$hfx" != - ]; then cat "$hfx" > "$dump"; else printf 'HTTP/1.1 %s\r\n\r\n' "$status" > "$dump"; fi
fi
if [ -n "$fixture" ]; then cat "$fixture" > "$out"
else echo "UNMATCHED $method $url" >> "$FAKE_LOG"; echo '{"errorMessages":["Not Found"]}' > "$out"; fi
[ -n "$wfmt" ] && printf '%s' "$status"
[ "$status" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"
# fake sleep: the seconds into the curl log, no wait
cat > "$T/bin/sleep" <<'EOF'
#!/bin/sh
echo "SLEEP $*" >> "$FAKE_LOG"
EOF
chmod +x "$T/bin/sleep"

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" "--- stderr" "$errout" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_eq()   { [ "$out" = "$1" ] && ok || bad "expected: $(printf '%s' "$1" | tr '\t' '|')"; }
expect_err()  { printf '%s\n' "$errout" | grep -qF -- "$1" && ok || bad "missing from stderr: $1"; }
expect_noerr() { if printf '%s\n' "$errout" | grep -qF -- "$1"; then bad "unexpected on stderr: $1"; else ok; fi; }
expect_log()  { grep -qF -- "$1" "$LOG" && ok || { bad "not in the curl log: $1"; sed 's/^/      log: /' "$LOG"; }; }
expect_nolog() { if grep -qF -- "$1" "$LOG"; then bad "unexpected in the curl log: $1"; else ok; fi; }
expect_calls() { local n; n=$(grep -c '^CALL ' "$LOG" | tr -d ' '); [ "$n" = "$1" ] && ok || bad "$n curl calls, expected $1"; }
# no secret in any output of any adapter run (collected in $T/all.out)
ALL="$T/all.out"
: > "$ALL"

# map lines: route <METHOD> <url glob> <status> <fixture> [headers fixture|-] [once]; fixture <name> (body on stdin)
route()   { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$FX/$4" "$( [ "${5:--}" = - ] && echo - || echo "$FX/$5")" "${6:--}" >> "$MAP"; }
fixture() { cat > "$FX/$1"; }
conf()    { printf '%s\n' "$@" > "$P/ai/autopilot.conf"; }
CLOUD="tracker.host = acme.atlassian.net"
DC_CONF() { conf "tracker = jira" "jira.api = dc" "tracker.host = jira.example.com:8443/jira" "tracker.project = PROJ" "label = regent" "$@"; }
CL_CONF() { conf "tracker = jira" "$CLOUD" "tracker.project = PROJ" "label = regent" "$@"; }

# jira <verb> [args]: the adapter in the project with the fake curl (NOEMAIL=1: no REGENT_JIRA_EMAIL)
jira() {
  local em="REGENT_JIRA_EMAIL=$EMAIL"
  [ -z "${NOEMAIL:-}" ] || em="REGENT_JIRA_NONE=1"
  : > "$LOG"; rm -f "$LOG.used"
  out=$(cd "$P" && env PATH="$T/bin:$PATH" HOME="$T" REGENT_AUTOPILOT_ENV="$T/none.env" \
    REGENT_TRACKER_TOKEN="$TOKEN" "$em" REGENT_TRACKER_PAGE_SIZE=2 ${MAXV:+REGENT_TRACKER_MAX=$MAXV} \
    FAKE_MAP="$MAP" FAKE_LOG="$LOG" "$BASH" "$TRK/tracker-jira.sh" "$@" 2>"$T/stderr")
  code=$?
  errout=$(cat "$T/stderr")
  cat "$LOG" >> "$T/all.log"
  printf '%s\n%s\n' "$out" "$errout" >> "$ALL"
}

TAB=$(printf '\t')
# the comment file: quotes, a backslash, a newline and a tab must round-trip
printf 'He said "ok" \\ path\nnext line\tafter tab\n' > "$T/comment.txt"
# adf_text <data file>: the text of the ADF body posted in <data file> (the adapter's own jq definitions)
JQ_LIB=$(sed -n "/^JQ_DEFS='/,/^'/p" "$TRK/tracker-lib.sh" | sed '1d;$d')
JQ_JIRA=$(sed -n "/^JIRA_DEFS=\$(cat <<'EOF'/,/^EOF/p" "$TRK/tracker-jira.sh" | sed '1d;$d')
adf_text() { jq -j "$JQ_LIB$JQ_JIRA $2 | adf_text" "$1"; }

CL='https://acme.atlassian.net/rest/api/3'
DC='https://jira.example.com:8443/jira/rest/api/2'

# ======================================== auth ======================================================
MAP="$T/auth.map"; : > "$MAP"
fixture myself-cloud <<'EOF'
{"accountId":"5b10ac8d82e05b22cc7d4ef5","emailAddress":"bot@example.com","displayName":"Regent Bot"}
EOF
fixture myself-dc <<'EOF'
{"name":"regent-bot","key":"JIRAUSER10100","displayName":"Regent Bot"}
EOF
route GET "$CL/myself" 200 myself-cloud
route GET "$DC/myself" 200 myself-dc

name="auth: cloud → Basic base64(email:token) on curl's stdin, not in its argv; whoami → accountId"
CL_CONF
jira whoami
expect_code 0
expect_eq "5b10ac8d82e05b22cc7d4ef5"
expect_log "CALL GET $CL/myself"
expect_log "HEADER Authorization: Basic $BASIC"
expect_log "HEADER Accept: application/json"
expect_log "ARGV --fail-with-body --silent --show-error --max-time 30 -X GET"
grep '^ARGV' "$LOG" | grep -qE -- '-D [^ ]*/regent-tracker\.[^/ ]*/head\.' && ok || bad "no -D <file under TRK_TMP> on the Jira adapter's curl (TRK_RETRY)"
expect_nolog "UNMATCHED"

name="auth: dc → Bearer token; whoami → name"
DC_CONF
jira whoami
expect_code 0
expect_eq "regent-bot"
expect_log "HEADER Authorization: Bearer $TOKEN"
expect_nolog "Basic"

name="auth: cloud without REGENT_JIRA_EMAIL → exit 2, no call"
CL_CONF
NOEMAIL=1 jira whoami
expect_code 2
expect_err "REGENT_JIRA_EMAIL not set"
expect_calls 0
name="auth: dc needs no email"
DC_CONF
NOEMAIL=1 jira whoami
expect_code 0

# ======================================== config ======================================================
name="config: tracker.host empty → exit 2; a host with a port and a context path is fine; a bad host → exit 2"
conf "tracker = jira" "tracker.project = PROJ"
jira whoami; expect_code 2; expect_err "tracker.host '' is not a Jira site"; expect_calls 0
conf "tracker = jira" "tracker.host = acme.atlassian.net/../x" "tracker.project = PROJ"
jira whoami; expect_code 2
conf "tracker = jira" "tracker.host = https://acme.atlassian.net" "tracker.project = PROJ"
jira whoami; expect_code 2
name="config: tracker.project proj → exit 2; P → exit 2 (two characters at least)"
conf "tracker = jira" "$CLOUD" "tracker.project = proj"
jira whoami; expect_code 2; expect_err "tracker.project 'proj' is not a Jira project key"
conf "tracker = jira" "$CLOUD" "tracker.project = P"
jira whoami; expect_code 2
name="config: a key proj-12 → exit 2, PROJ-0 → exit 2; PROJ-12 (and another project's OPS-3) → ok"
MAP="$T/state.map"; : > "$MAP"
fixture st-done <<'EOF'
{"key":"PROJ-12","fields":{"status":{"name":"Closed","statusCategory":{"key":"done","name":"Done"}}}}
EOF
fixture st-indet <<'EOF'
{"key":"OPS-3","fields":{"status":{"name":"In Progress","statusCategory":{"key":"indeterminate"}}}}
EOF
fixture st-new <<'EOF'
{"key":"PROJ-13","fields":{"status":{"name":"To Do","statusCategory":{"key":"new"}}}}
EOF
fixture jira-404 <<'EOF'
{"errorMessages":["Issue does not exist or you do not have permission to see it."],"errors":{}}
EOF
fixture jira-500 <<'EOF'
{"errorMessages":["Internal server error"]}
EOF
route GET "$CL/issue/PROJ-12?fields=status" 200 st-done
route GET "$CL/issue/OPS-3?fields=status" 200 st-indet
route GET "$CL/issue/PROJ-13?fields=status" 200 st-new
route GET "$CL/issue/PROJ-404?fields=status" 404 jira-404
route GET "$CL/issue/PROJ-500?fields=status" 500 jira-500
CL_CONF
jira state proj-12; expect_code 2; expect_calls 0
jira state PROJ-0; expect_code 2
jira state PROJ-12; expect_code 0

# ======================================== state ======================================================
name="state: done → closed, indeterminate and new → open, 404 → none, 500 → exit 1"
jira state PROJ-12; expect_eq closed
jira state OPS-3; expect_eq open
jira state PROJ-13; expect_eq open
jira state PROJ-404; expect_code 0; expect_eq none
jira state PROJ-500; expect_code 1; expect_err "ERROR 500"

# ======================================== list (cloud) ================================================
MAP="$T/list.map"; : > "$MAP"
fixture search-1 <<'EOF'
{"issues":[
 {"id":"10001","key":"PROJ-1","fields":{"summary":"First issue","labels":["regent","bug"],"creator":{"accountId":"acc-alice","displayName":"Alice"},
  "reporter":{"accountId":"acc-mallory"},"created":"2026-11-10T10:15:30.123+0100","updated":"2026-11-12T08:00:00.000+0000",
  "issuetype":{"id":"10004","name":"Bug","subtask":false},"priority":{"id":"2","name":"High"}}},
 {"id":"10002","key":"PROJ-2","fields":{"summary":"Tab\there\nand a newline","labels":["regent"],"creator":{"accountId":"acc-bob"},
  "created":"2026-11-10T23:30:00.000-0230","updated":"2026-11-11T00:00:00.000+0000","issuetype":{"name":"Story, big"},"priority":null}}],
 "nextPageToken":"tok/page+2=","isLast":false}
EOF
fixture search-2 <<'EOF'
{"issues":[
 {"id":"10003","key":"PROJ-3","fields":{"summary":"Third","labels":["regent","priority:high"],"creator":{"accountId":"acc-bob"},
  "created":"2026-11-11T09:00:00.000+0000","updated":"2026-11-11T09:00:00.000+0000","priority":{"name":"Highest"}}}],
 "isLast":true}
EOF
route GET "$CL/search/jql?jql=*&nextPageToken=tok%2Fpage%2B2%3D" 200 search-2
route GET "$CL/search/jql?jql=*" 200 search-1

name="list (cloud): two pages by nextPageToken, +0100 times → Z, creator's accountId, labels joined, a tab → space; native: the issue type's and the priority's names (a comma → space, null or absent left out)"
CL_CONF
jira list
expect_code 0
expect_eq "PROJ-1${TAB}acc-alice${TAB}regent,bug${TAB}2026-11-10T09:15:30Z${TAB}First issue${TAB}2026-11-12T08:00:00Z${TAB}Bug,High
PROJ-2${TAB}acc-bob${TAB}regent${TAB}2026-11-11T02:00:00Z${TAB}Tab here and a newline${TAB}2026-11-11T00:00:00Z${TAB}Story  big
PROJ-3${TAB}acc-bob${TAB}regent,priority:high${TAB}2026-11-11T09:00:00Z${TAB}Third${TAB}2026-11-11T09:00:00Z${TAB}Highest"
expect_log "&fields=summary,labels,creator,created,updated,issuetype,priority&maxResults=2"
expect_log "&maxResults=2&nextPageToken=tok%2Fpage%2B2%3D"
expect_calls 2
name="list (cloud): the JQL in the URL — project, label, statusCategory != Done, ORDER BY"
jql=$(printf '%s' "$(sed -n 's#^CALL GET .*/search/jql?jql=\([^&]*\)&.*#\1#p' "$LOG" | head -n 1)" | jq -Rr 'gsub("%(?<h>[0-9A-F]{2})"; .h | [ (explode | map(if . >= 65 then . - 55 else . - 48 end) | .[0] * 16 + .[1]) ] | implode)')
[ "$jql" = 'project = "PROJ" AND labels = "regent" AND statusCategory != Done ORDER BY created ASC, key ASC' ] && ok || { out=$jql; bad "the JQL"; }
name="list (cloud): REGENT_TRACKER_MAX 2 → the WARN, no second page"
MAXV=2 jira list
expect_code 0
expect_err "WARN more than 2 items at /search/jql — stopped at 2"
expect_calls 1
name="labeled (cloud): the same search with the label, fields=creator → key and creator"
MAP="$T/labeled.map"; : > "$MAP"
fixture labeled <<'EOF'
{"issues":[{"key":"OPS-7","fields":{"creator":{"accountId":"acc-carol"}}}],"isLast":true}
EOF
route GET "$CL/search/jql?jql=*&fields=creator&*" 200 labeled
jira labeled regent-stop
expect_code 0
expect_eq "OPS-7${TAB}acc-carol"
expect_log "labels%20%3D%20%22regent-stop%22"
name="list: a label with a quote and a backslash is escaped in the JQL"
jira labeled 'a"b\c'
expect_log "labels%20%3D%20%22a%5C%22b%5C%5Cc%22"

# ======================================== list (dc) ===================================================
MAP="$T/list-dc.map"; : > "$MAP"
fixture dc-search-1 <<'EOF'
{"startAt":0,"maxResults":2,"total":3,"issues":[
 {"key":"PROJ-1","fields":{"summary":"One","labels":["regent"],"creator":{"name":"alice","key":"JIRAUSER1"},"created":"2026-11-10T10:00:00.000+0100","updated":"2026-11-10T10:00:00.000+0100",
  "issuetype":{"name":"Bug"},"priority":{"name":"Major"}}},
 {"key":"PROJ-2","fields":{"summary":"Two","labels":["regent"],"creator":{"name":"bob"},"created":"2026-11-10T11:00:00.000+0100","updated":"2026-11-10T12:00:00.000+0100"}}]}
EOF
fixture dc-search-2 <<'EOF'
{"startAt":2,"maxResults":2,"total":3,"issues":[
 {"key":"PROJ-4","fields":{"summary":"Four","labels":["regent"],"creator":{"name":"alice"},"created":"2026-11-11T10:00:00.000+0000","updated":"2026-11-11T10:00:00.000+0000"}}]}
EOF
route GET "$DC/search?jql=*&startAt=0&maxResults=2" 200 dc-search-1
route GET "$DC/search?jql=*&startAt=2&maxResults=2" 200 dc-search-2
name="list (dc): /search with startAt 0 and 2 (total 3), the creator's name; native: the issue type and the priority"
DC_CONF
jira list
expect_code 0
expect_eq "PROJ-1${TAB}alice${TAB}regent${TAB}2026-11-10T09:00:00Z${TAB}One${TAB}2026-11-10T09:00:00Z${TAB}Bug,Major
PROJ-2${TAB}bob${TAB}regent${TAB}2026-11-10T10:00:00Z${TAB}Two${TAB}2026-11-10T11:00:00Z${TAB}
PROJ-4${TAB}alice${TAB}regent${TAB}2026-11-11T10:00:00Z${TAB}Four${TAB}2026-11-11T10:00:00Z${TAB}"
expect_log "CALL GET $DC/search?jql=project%20%3D%20%22PROJ%22"
expect_calls 2
name="list (dc): REGENT_TRACKER_MAX 2 → the WARN"
MAXV=2 jira list
expect_err "WARN more than 2 items at /search — stopped at 2"
expect_calls 1

# ======================================== show ======================================================
MAP="$T/show.map"; : > "$MAP"
fixture show-adf <<'EOF'
{"key":"PROJ-5","fields":{"summary":"Add ping","description":{"type":"doc","version":1,"content":[
  {"type":"heading","attrs":{"level":2},"content":[{"type":"text","text":"Goal"}]},
  {"type":"paragraph","content":[{"type":"text","text":"Add a ","marks":[{"type":"strong"}]},{"type":"text","text":"ping endpoint"},
     {"type":"hardBreak"},{"type":"text","text":"for "},{"type":"mention","attrs":{"id":"acc-alice","text":"@Alice"}},{"type":"text","text":"."}]},
  {"type":"bulletList","content":[
     {"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"GET /ping"}]}]},
     {"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"returns pong"}]}]}]},
  {"type":"codeBlock","attrs":{"language":"bash"},"content":[{"type":"text","text":"curl /ping\necho done"}]},
  {"type":"orderedList","content":[{"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"first"}]}]},
     {"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"second"}]}]}]},
  {"type":"blockquote","content":[{"type":"paragraph","content":[{"type":"text","text":"quoted"}]}]},
  {"type":"rule"},
  {"type":"paragraph","content":[{"type":"emoji","attrs":{"shortName":":smile:","text":"😄"}},{"type":"text","text":" see "},
     {"type":"inlineCard","attrs":{"url":"https://example.com/x"}}]}]},
  "issuelinks":[
    {"type":{"name":"Blocks","inward":"is blocked by","outward":"blocks"},"inwardIssue":{"key":"PROJ-1"}},
    {"type":{"name":"Blocks"},"outwardIssue":{"key":"PROJ-9"}},
    {"type":{"name":"Relates"},"inwardIssue":{"key":"PROJ-8"}},
    {"type":{"name":"Blocks"},"inwardIssue":{"key":"OPS-3"}}]}}
EOF
fixture show-plain <<'EOF'
{"key":"PROJ-6","fields":{"summary":"Plain","description":"h1. Title\n# not a list\n*not bold*","issuelinks":[]}}
EOF
fixture show-empty <<'EOF'
{"key":"PROJ-7","fields":{"summary":"Empty","description":null,"issuelinks":[{"type":{"name":"Blocks"},"inwardIssue":{"key":"PROJ-2"}}]}}
EOF
route GET "$CL/issue/PROJ-5?fields=summary,description,issuelinks" 200 show-adf
route GET "$CL/issue/PROJ-7?fields=summary,description,issuelinks" 200 show-empty
route GET "$DC/issue/PROJ-6?fields=summary,description,issuelinks" 200 show-plain
name="show (cloud): ADF → the exact text (heading, hardBreak, mention, lists, code block, quote, rule, emoji, card); Blocked by from inward Blocks links"
CL_CONF
jira show PROJ-5
expect_code 0
expect_eq 'Add ping

## Goal

Add a ping endpoint
for @Alice.

- GET /ping
- returns pong

```bash
curl /ping
echo done
```

1. first
2. second

> quoted

---

😄 see https://example.com/x

Blocked by: PROJ-1, OPS-3'
name="show (cloud): no description, one inward link → the title, blank, the Blocked by line"
jira show PROJ-7
expect_eq 'Empty

Blocked by: PROJ-2'
name="show (dc): the string as it is, no links → no Blocked by line"
DC_CONF
jira show PROJ-6
expect_code 0
expect_eq 'Plain

h1. Title
# not a list
*not bold*'

# ======================================== comments ======================================================
MAP="$T/comments.map"; : > "$MAP"
fixture cm-1 <<'EOF'
{"startAt":0,"maxResults":2,"total":3,"comments":[
 {"id":"1","author":{"accountId":"acc-alice","name":"alice"},"created":"2026-11-11T08:00:00.000+0000","body":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"old"}]}]}},
 {"id":"2","author":{"accountId":"acc-bob","name":"bob"},"created":"2026-11-12T01:00:00.000+0100","body":{"type":"doc","version":1,"content":[{"type":"paragraph","content":[{"type":"text","text":"exactly at since"}]}]}}]}
EOF
fixture cm-2 <<'EOF'
{"startAt":2,"maxResults":2,"total":3,"comments":[
 {"id":"3","author":{"accountId":"acc-alice","name":"alice"},"created":"2026-11-12T10:30:00.000+0100","body":{"type":"doc","version":1,"content":[
   {"type":"paragraph","content":[{"type":"text","text":"Answer: \"yes\""},{"type":"hardBreak"},{"type":"text","text":"use C:\\tmp\tok"}]},
   {"type":"paragraph","content":[{"type":"text","text":"Regent autopilot: `/regent approve`"}]}]}}]}
EOF
fixture cm-dc <<'EOF'
{"startAt":0,"maxResults":50,"total":1,"comments":[
 {"id":"9","author":{"name":"alice","key":"JIRAUSER1"},"created":"2026-11-12T09:00:00.000+0000","body":"plain\nline 2"}]}
EOF
route GET "$CL/issue/PROJ-5/comment?orderBy=created&startAt=0&maxResults=2" 200 cm-1
route GET "$CL/issue/PROJ-5/comment?orderBy=created&startAt=2&maxResults=2" 200 cm-2
route GET "$DC/issue/PROJ-6/comment?orderBy=created&startAt=0&maxResults=2" 200 cm-dc
name="comments (cloud): two pages by startAt, only newer than <since>, ADF flattened and escaped, UTC times"
CL_CONF
jira comments PROJ-5 2026-11-12T00:00:00Z
expect_code 0
expect_eq "acc-alice${TAB}2026-11-12T09:30:00Z${TAB}Answer: \"yes\"\\nuse C:\\\\tmp\\tok\\n\\nRegent autopilot: \`/regent approve\`"
expect_calls 2
name="comments (dc): the author's name, the string body; a short page (maxResults 50 > 1) ends the paging"
DC_CONF
jira comments PROJ-6 2026-11-01T00:00:00Z
expect_code 0
expect_eq "alice${TAB}2026-11-12T09:00:00Z${TAB}plain\\nline 2"
expect_calls 1

# ======================================== label ======================================================
MAP="$T/label.map"; : > "$MAP"
fixture empty <<'EOF'
EOF
fixture transitions <<'EOF'
{"fields":{"status":{"id":"1","name":"To Do"}},
 "transitions":[{"id":"11","name":"Back to do","to":{"name":"To Do"}},{"id":"21","name":"Start work","to":{"name":"In Progress"}},
 {"id":"31","name":"Done","to":{"name":"Done"}}]}
EOF
route PUT "$CL/issue/PROJ-5" 204 empty
route GET "$CL/issue/PROJ-5?fields=status&expand=transitions" 200 transitions
route POST "$CL/issue/PROJ-5/transitions" 204 empty
name="label: one PUT with add and remove; a label that is no runner state → no status call"
CL_CONF
jira label PROJ-5 +size:M -regent-needs-human
expect_code 0
expect_eq ""
expect_calls 1
expect_log "CALL PUT $CL/issue/PROJ-5"
jq -ce . "$LOG.data.0" > "$T/put.json" 2>/dev/null
[ "$(cat "$T/put.json")" = '{"update":{"labels":[{"add":"size:M"},{"remove":"regent-needs-human"}]}}' ] && ok \
  || { out=$(cat "$LOG.data.0" 2>/dev/null); bad "the PUT body"; }
jira label PROJ-5 +regent-approved
expect_calls 1
name="label: a label with a space → exit 2, no call"
jira label PROJ-5 "+needs review"
expect_code 2
expect_err "a Jira label has no space"
expect_calls 0
name="label: +regent-working with the default status.working → one GET with the transitions, POST {transition: {id: 21}} (the target status)"
CL_CONF
jira label PROJ-5 +regent-working
expect_code 0
expect_calls 3
expect_log "CALL GET $CL/issue/PROJ-5?fields=status&expand=transitions"
expect_log "CALL POST $CL/issue/PROJ-5/transitions"
[ "$(jq -c . "$LOG.data.1" 2>/dev/null)" = '{"transition":{"id":"21"}}' ] && ok || { out=$(cat "$LOG.data.1" 2>/dev/null); bad "the transition body"; }
name="label: a transition by its id or its name"
CL_CONF "status.review = 31" "status.parked = back to DO"
jira label PROJ-5 +regent-review -regent-working
[ "$(jq -c . "$LOG.data.1" 2>/dev/null)" = '{"transition":{"id":"31"}}' ] && ok || bad "review: not transition 31"
CL_CONF "status.parked = back to DO"
jira label PROJ-5 +regent-failed
[ "$(jq -c . "$LOG.data.1" 2>/dev/null)" = '{"transition":{"id":"11"}}' ] && ok || bad "parked: not transition 11"
name="label: the issue already in the status → no POST"
CL_CONF "status.parked = to do"
jira label PROJ-5 +regent-needs-human
expect_code 0; expect_calls 2; expect_nolog "CALL POST"
name="label: off → labels only, no status call"
CL_CONF "status.working = off"
jira label PROJ-5 +regent-working
expect_code 0; expect_calls 1
name="label: no matching status or transition → the WARN, exit 0, no POST"
CL_CONF
jira label PROJ-5 +regent-needs-human
expect_code 0
expect_err "WARN status.parked: none of 'Blocked,On Hold' is the status of PROJ-5 or a transition offered from it — labels only"
expect_nolog "CALL POST"
name="label: the transition refused → exit 1"
MAP="$T/label-err.map"; grep -v '^POST' "$T/label.map" > "$MAP"
printf '{"errorMessages":["no"]}' | fixture tr-err
route POST "$CL/issue/PROJ-5/transitions" 400 tr-err
CL_CONF
jira label PROJ-5 +regent-working
expect_code 1; expect_err "ERROR 400"
MAP="$T/label.map"

# ======================================== status-check (doctor) ========================================
MAP="$T/statuses.map"; : > "$MAP"
fixture statuses <<'EOF'
[{"name":"Task","statuses":[{"id":"1","name":"To Do"},{"id":"3","name":"In Progress"},{"id":"10002","name":"Code Review"}]},
 {"name":"Bug","statuses":[{"id":"1","name":"To Do"},{"id":"6","name":"Done"}]}]
EOF
route GET "$CL/project/PROJ/statuses" 200 statuses
name="status-check: against the project's statuses (by name or id); status.todo ignored on Jira"
W="a status of project PROJ"
CL_CONF "status.todo = Backlog" "status.parked = 6"
jira status-check
expect_code 0; expect_calls 1
expect_eq "todo${TAB}ignored${TAB}Backlog${TAB}$W
working${TAB}ok${TAB}In Progress${TAB}$W
review${TAB}ok${TAB}Code Review${TAB}$W
parked${TAB}ok${TAB}Done${TAB}$W"
CL_CONF "status.working = WIP" "status.review = off"
jira status-check
expect_eq "working${TAB}none${TAB}WIP${TAB}$W
review${TAB}off${TAB}${TAB}$W
parked${TAB}none${TAB}Blocked,On Hold${TAB}$W"

# ======================================== comment ======================================================
MAP="$T/comment.map"; : > "$MAP"
fixture posted <<'EOF'
{"id":"10100","created":"2026-11-23T10:15:30.123+0100","author":{"accountId":"acc-bot"}}
EOF
route POST "$CL/issue/PROJ-5/comment" 201 posted
route POST "$DC/issue/PROJ-6/comment" 201 posted
name="comment (cloud): the body is ADF and adf_text of it is the file without its final newline; created in UTC"
CL_CONF
jira comment PROJ-5 "$T/comment.txt"
expect_code 0
expect_eq "2026-11-23T09:15:30Z"
jq -e '.body.type == "doc" and .body.version == 1' "$LOG.data.0" >/dev/null 2>&1 && ok || bad "not an ADF doc: $(cat "$LOG.data.0")"
adf_text "$LOG.data.0" .body > "$T/back.txt"
printf 'He said "ok" \\ path\nnext line\tafter tab' > "$T/expect.txt"
cmp -s "$T/back.txt" "$T/expect.txt" && ok || bad "adf_text of the posted body differs: $(od -c "$T/back.txt" | head -n 3)"
jq -e '[.. | objects | select(.type == "text") | .text] | all(. != "")' "$LOG.data.0" >/dev/null && ok || bad "an empty text node"
jq -e '[.. | objects | select(.type == "text") | has("marks")] | any | not' "$LOG.data.0" >/dev/null && ok || bad "a text node with marks"
name="comment (cloud): an empty file → one empty paragraph; paragraphs and a code fence"
: > "$T/empty.txt"
jira comment PROJ-5 "$T/empty.txt"
[ "$(jq -c .body "$LOG.data.0")" = '{"type":"doc","version":1,"content":[{"type":"paragraph","content":[]}]}' ] && ok || bad "empty body: $(cat "$LOG.data.0")"
printf 'Regent autopilot: delivered\n\n```\nmake check\n```\n\nbranch `regent/proj-5-x`\n' > "$T/blocks.txt"
jira comment PROJ-5 "$T/blocks.txt"
[ "$(jq -c '[.body.content[].type]' "$LOG.data.0")" = '["paragraph","codeBlock","paragraph"]' ] && ok || bad "blocks: $(cat "$LOG.data.0")"
adf_text "$LOG.data.0" .body > "$T/back.txt"; printf '%s' "$(cat "$T/blocks.txt")" > "$T/expect.txt"
cmp -s "$T/back.txt" "$T/expect.txt" && ok || bad "blocks do not round-trip: $(cat "$T/back.txt")"
name="comment (dc): the posted body is the file as it is"
DC_CONF
jira comment PROJ-6 "$T/comment.txt"
expect_code 0
jq -j .body "$LOG.data.0" > "$T/posted"
cmp -s "$T/posted" "$T/comment.txt" && ok || bad "dc body differs: $(cat "$LOG.data.0")"
name="comment: a 40 000-character file → cut at 32 000 with the note (dc and cloud)"
awk 'BEGIN { for (i = 0; i < 4000; i++) printf "abcdefghi\n" }' > "$T/long.txt"
jira comment PROJ-6 "$T/long.txt"
jq -j .body "$LOG.data.0" > "$T/posted"
n=$(jq -r '.body | length' "$LOG.data.0")
[ "$(head -c 32000 "$T/posted")" = "$(head -c 32000 "$T/long.txt")" ] && ok || bad "the first 32 000 characters differ"
[ "$(tail -n 1 "$T/posted")" = "… (cut: Jira's 32 767-character field limit)" ] && ok || bad "no cut note: $(tail -n 1 "$T/posted")"
[ "$n" -le 32767 ] && ok || bad "the cut body has $n characters"
CL_CONF
jira comment PROJ-5 "$T/long.txt"
adf_text "$LOG.data.0" .body | tail -n 1 > "$T/last"
[ "$(cat "$T/last")" = "… (cut: Jira's 32 767-character field limit)" ] && ok || bad "cloud: no cut note"

# ======================================== create ======================================================
MAP="$T/create.map"; : > "$MAP"
fixture created <<'EOF'
{"id":"10200","key":"PROJ-42","self":"https://acme.atlassian.net/rest/api/3/issue/10200"}
EOF
route POST "$CL/issue" 201 created
route POST "$DC/issue" 201 created
name="create (cloud): POST /issue with project.key, issuetype.name = jira.issue_type, summary, labels, ADF description → the key"
CL_CONF "jira.issue_type = Story"
printf 'Part 1 of 2 of PROJ-5.\nBlocked by: PROJ-41\n' > "$T/child.md"
jira create "Child one" "$T/child.md" "regent,bug"
expect_code 0
expect_eq "PROJ-42"
jq -e '.fields.project.key == "PROJ" and .fields.issuetype.name == "Story" and .fields.summary == "Child one"
       and .fields.labels == ["regent","bug"] and .fields.description.type == "doc"' "$LOG.data.0" >/dev/null && ok \
  || bad "the create body: $(cat "$LOG.data.0")"
adf_text "$LOG.data.0" .fields.description > "$T/back.txt"
[ "$(cat "$T/back.txt")" = "$(cat "$T/child.md")" ] && ok || bad "description: $(cat "$T/back.txt")"
name="create: an empty file → no description; no labels → an empty list; the default issue type Task (dc)"
DC_CONF
jira create "Report" "$T/empty.txt" ""
expect_code 0
jq -e '(.fields | has("description") | not) and .fields.labels == [] and .fields.issuetype.name == "Task"' "$LOG.data.0" >/dev/null && ok \
  || bad "the create body: $(cat "$LOG.data.0")"
name="create: a label with a space → exit 2, no call"
jira create "X" "$T/empty.txt" "regent,needs review"
expect_code 2; expect_calls 0

# ======================================== MR verbs ======================================================
MAP="$T/mr.map"; : > "$MAP"
CL_CONF
name="the MR verbs: Trello's answers, no curl call at all"
jira mr-open PROJ-5; expect_code 0; expect_eq 0; expect_calls 0
jira mr-create regent/proj-5-x master "T" "$T/comment.txt" --draft; expect_code 0; expect_eq ""; expect_calls 0
jira mr-ready regent/proj-5-x; expect_code 0; expect_eq ""; expect_calls 0
jira base-protected master; expect_code 0; expect_eq unknown; expect_calls 0
jira mr-status regent/proj-5-x; expect_code 0; expect_eq "none${TAB}none${TAB}unknown${TAB}-"; expect_calls 0
jira mr-comments regent/proj-5-x 2026-11-11T00:00:00Z; expect_code 0; expect_eq ""; expect_calls 0
jira mr-reply regent/proj-5-x 1 "$T/comment.txt"; expect_code 0; expect_eq ""; expect_calls 0
jira ci-log regent/proj-5-x; expect_code 0; expect_eq ""; expect_calls 0
jira mr-merged; expect_code 0; expect_eq ""; expect_calls 0
jira mr-body regent/proj-5-x; expect_code 0; expect_eq ""; expect_calls 0

# ======================================== issue-types (doctor) ===========================================
MAP="$T/types.map"; : > "$MAP"
fixture types-cloud <<'EOF'
{"issueTypes":[{"id":"1","name":"Task"},{"id":"2","name":"Bug"}],"maxResults":50,"startAt":0,"total":2}
EOF
route GET "$CL/issue/createmeta/PROJ/issuetypes" 200 types-cloud
name="issue-types: the names of createmeta's issue types; other adapters refuse the verb"
jira issue-types
expect_code 0
expect_eq "Task
Bug"
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_TRACKER_TOKEN="$TOKEN" FAKE_MAP="$MAP" FAKE_LOG="$LOG" \
  "$BASH" "$TRK/tracker-github.sh" issue-types 2>&1); code=$?
expect_code 2

# ======================================== 429 retry ======================================================
fixture h429-0 <<'EOF'
HTTP/2 429
retry-after: 0
content-type: application/json

EOF
fixture h429-120 <<'EOF'
HTTP/2 429
Retry-After: 120

EOF
fixture h429-none <<'EOF'
HTTP/2 429

EOF
fixture rate <<'EOF'
{"errorMessages":["Rate limit exceeded"]}
EOF
CL_CONF
name="429: Retry-After 0 (once), then 200 → the answer, two calls, a wait of 0 s"
MAP="$T/429a.map"; : > "$MAP"
route GET "$CL/myself" 429 rate h429-0 once
route GET "$CL/myself" 200 myself-cloud
jira whoami
expect_code 0
expect_eq "5b10ac8d82e05b22cc7d4ef5"
expect_calls 2
expect_log "SLEEP 0"
name="429: Retry-After 120 → exit 1 with ERROR 429 at once, one call, no wait"
MAP="$T/429b.map"; : > "$MAP"
route GET "$CL/myself" 429 rate h429-120
jira whoami
expect_code 1
expect_err "ERROR 429 rate limited — Retry-After 120 s"
expect_calls 1
expect_nolog "SLEEP"
name="429: three 429 (no Retry-After: 5 s each) → exit 1 after 3 calls"
MAP="$T/429c.map"; : > "$MAP"
route GET "$CL/myself" 429 rate h429-none
jira whoami
expect_code 1
expect_err "ERROR 429"
expect_calls 3
[ "$(grep -c '^SLEEP 5$' "$LOG" | tr -d ' ')" = 2 ] && ok || bad "not two waits of 5 s: $(grep SLEEP "$LOG")"
name="429: the other adapters keep their argv (no -D) and do not retry"
MAP="$T/429d.map"; : > "$MAP"
printf 'tracker = gitlab\ntracker.host = git.example.com\ntracker.project = g/app\n' > "$P/ai/autopilot.conf"
route GET "https://git.example.com/api/v4/user" 429 rate h429-0
: > "$LOG"
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_TRACKER_TOKEN="$TOKEN" FAKE_MAP="$MAP" FAKE_LOG="$LOG" \
  "$BASH" "$TRK/tracker-gitlab.sh" whoami 2>&1); code=$?
expect_code 1
expect_calls 1
expect_nolog " -D "

# ======================================== secrets ======================================================
name="the token, the email and the Basic value never appear in stdout or stderr"
if grep -qF -e "$TOKEN" -e "$EMAIL" -e "$BASIC" "$ALL"; then bad "a secret in the output"; else ok; fi
name="the token, the email and the Basic value never appear on curl's command line"
if grep '^ARGV' "$T/all.log" | grep -qF -e "$TOKEN" -e "$EMAIL" -e "$BASIC"; then bad "a secret in curl's argv"; else ok; fi
name="an API error text has the Basic value masked"
MAP="$T/echo.map"; : > "$MAP"
printf '{"errorMessages":["bad header Basic %s"]}\n' "$BASIC" > "$FX/echo"
route GET "$CL/myself" 401 echo
CL_CONF
jira whoami
expect_code 1
expect_err "bad header Basic ***"

echo "autopilot-jira.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
