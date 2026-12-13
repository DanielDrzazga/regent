#!/usr/bin/env bash
# Tests for the autopilot tracker adapters (scripts/autopilot/tracker-github.sh, tracker-gitlab.sh,
# tracker-trello.sh) — a fixture project in a temp directory and a fake `curl` first on PATH that maps
# method + URL to an inline fixture and logs every call (URL, headers, body, argv). No network.
# Usage: bash scripts/tests/autopilot-trackers.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
TRK="$HERE/../autopilot"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-trackers-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
P="$T/proj"
FX="$T/fx"
LOG="$T/curl.log"
TOKEN="tok-SECRET-4242"
TRELLO_KEY="key-SECRET-7373"
pass=0
fail=0
name=""
out=""
errout=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-trackers.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

mkdir -p "$P/ai/docs" "$T/bin" "$FX"

# fake curl: reads the curl config from stdin (url, header), -X, -o, -w, -H, --data-binary @file; the map
# $FAKE_MAP has lines `METHOD <TAB> url glob <TAB> status <TAB> fixture`; the first match answers, none → 404.
# Logs `CALL <method> <url>`, `HEADER <h>`, `ARGV <args>`, `DATA <n>` (the body is kept in $LOG.data.<n>).
# GitHub Projects GraphQL: the operation in the body joins the URL as #project (the query), #add
# (addProjectV2ItemById) or #update (updateProjectV2ItemFieldValue) — for the routes and the log.
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
method=GET out=/dev/stdout wfmt="" data="" argv="$*"
headers=()
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    -o) out=$2; shift ;;
    -w) wfmt=$2; shift ;;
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
if [ -n "$data" ] && [ "${url##*/}" = graphql ]; then
  if grep -q addProjectV2ItemById "$data"; then url="$url#add"
  elif grep -q updateProjectV2ItemFieldValue "$data"; then url="$url#update"
  elif grep -q 'projectV2(number' "$data"; then url="$url#project"; fi
fi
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
status=404 fixture=""
while IFS="$(printf '\t')" read -r m pat st fx; do
  [ "$m" = "$method" ] || continue
  case "$url" in $pat) status=$st; fixture=$fx; break ;; esac
done < "$FAKE_MAP"
if [ -n "$fixture" ]; then cat "$fixture" > "$out"
else echo "UNMATCHED $method $url" >> "$FAKE_LOG"; echo '{"message":"Not Found"}' > "$out"; fi
[ -n "$wfmt" ] && printf '%s' "$status"
[ "$status" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" "--- stderr" "$errout" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_eq()   { [ "$out" = "$1" ] && ok || bad "expected: $(printf '%s' "$1" | tr '\t' '|')"; }
expect_err()  { printf '%s\n' "$errout" | grep -qF -- "$1" && ok || bad "missing from stderr: $1"; }
expect_log()  { grep -qF -- "$1" "$LOG" && ok || { bad "not in the curl log: $1"; sed 's/^/      log: /' "$LOG"; }; }
expect_nolog() { if grep -qF -- "$1" "$LOG"; then bad "unexpected in the curl log: $1"; else ok; fi; }
# no secret in any output of any adapter run (collected in $T/all.out)
ALL="$T/all.out"
: > "$ALL"

# map lines: route <METHOD> <url glob> <status> <fixture name>; fixture <name> (body on stdin)
route()   { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$FX/$4" >> "$MAP"; }
fixture() { cat > "$FX/$1"; }
conf()    { printf '%s\n' "$@" > "$P/ai/autopilot.conf"; }

# trk <tracker> <verb> [args]: the adapter in the project with the fake curl
trk() {
  local t=$1; shift
  : > "$LOG"
  out=$(cd "$P" && env PATH="${FAKE_BIN:-$T/bin}:$PATH" HOME="$T" REGENT_AUTOPILOT_ENV="$T/none.env" \
    REGENT_TRACKER_TOKEN="$TOKEN" REGENT_TRELLO_KEY="$TRELLO_KEY" REGENT_TRACKER_PAGE_SIZE=2 ${MAXV:+REGENT_TRACKER_MAX=$MAXV} \
    FAKE_MAP="$MAP" FAKE_LOG="$LOG" "$BASH" "$TRK/tracker-$t.sh" "$@" 2>"$T/stderr")
  code=$?
  errout=$(cat "$T/stderr")
  cat "$LOG" >> "$T/all.log"
  printf '%s\n%s\n' "$out" "$errout" >> "$ALL"
}

TAB=$(printf '\t')
# the comment file: quotes, a backslash, a newline and a tab must round-trip
printf 'He said "ok" \\ path\nnext line\tafter tab\n' > "$T/comment.txt"
# check_posted <n>: the logged request body <n> is valid JSON whose <field> equals the comment file
check_posted() {
  if jq -j ".$2" "$LOG.data.$1" > "$T/posted" 2>/dev/null && cmp -s "$T/posted" "$T/comment.txt"; then ok
  else bad "posted .$2 differs from the file: $(cat "$LOG.data.$1" 2>/dev/null)"; fi
}

# ======================================== GitHub ========================================================
MAP="$T/github.map"; : > "$MAP"
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice,bob"
GH='https://api.github.com/repos/acme/app'

fixture gh-issues-1 <<'EOF'
[{"number":1,"state":"open","title":"First issue","user":{"login":"alice"},"created_at":"2026-11-10T10:00:00Z","updated_at":"2026-11-12T08:00:00Z",
  "labels":[{"name":"regent"},{"name":"bug"}],"type":{"id":7,"name":"Bug","color":"red"}},
 {"number":2,"state":"open","title":"A pull request","user":{"login":"alice"},"created_at":"2026-11-10T11:00:00Z",
  "labels":[{"name":"regent"}],"pull_request":{"url":"x"}}]
EOF
fixture gh-issues-2 <<'EOF'
[{"number":3,"state":"open","title":"Tab\there\nand a newline","user":{"login":"bob"},"created_at":"2026-11-11T09:00:00Z",
  "labels":[{"name":"regent"}],"type":null},
 {"number":4,"state":"open","title":"Not opted in","user":{"login":"bob"},"created_at":"2026-11-11T10:00:00Z",
  "labels":[{"name":"bug"}]}]
EOF
fixture empty-array <<'EOF'
[]
EOF
route GET "$GH/issues?state=open&labels=regent&*&page=1" 200 gh-issues-1
route GET "$GH/issues?state=open&labels=regent&*&page=2" 200 gh-issues-2
route GET "$GH/issues?state=open&labels=regent&*&page=3" 200 empty-array

name="github list: two pages, pull requests and issues without the label left out; the issue type's name as the native column (null: empty)"
trk github list
expect_code 0
expect_eq "1${TAB}alice${TAB}regent,bug${TAB}2026-11-10T10:00:00Z${TAB}First issue${TAB}2026-11-12T08:00:00Z${TAB}Bug
3${TAB}bob${TAB}regent${TAB}2026-11-11T09:00:00Z${TAB}Tab here and a newline${TAB}2026-11-11T09:00:00Z${TAB}"
expect_log "CALL GET $GH/issues?state=open&labels=regent&sort=created&direction=asc&per_page=2&page=2"
expect_log "HEADER Authorization: Bearer $TOKEN"
expect_log "HEADER X-GitHub-Api-Version: 2022-11-28"
expect_log "ARGV --fail-with-body --silent --show-error --max-time 30"
expect_nolog "UNMATCHED"

name="github list: paging stops at the cap with a WARN"
MAXV=2 trk github list
expect_code 0
expect_eq "1${TAB}alice${TAB}regent,bug${TAB}2026-11-10T10:00:00Z${TAB}First issue${TAB}2026-11-12T08:00:00Z${TAB}Bug"
expect_err "WARN more than 2 items at /repos/acme/app/issues — stopped at 2"
expect_nolog "&page=2"

fixture gh-issue-1 <<'EOF'
{"number":1,"title":"First issue","body":"Line one\n\nLine \"two\""}
EOF
route GET "$GH/issues/1" 200 gh-issue-1
name="github show: title, blank line, body"
trk github show 1
expect_code 0
expect_eq 'First issue

Line one

Line "two"'

fixture gh-comments <<'EOF'
[{"user":{"login":"alice"},"created_at":"2026-11-11T08:00:00Z","updated_at":"2026-11-12T08:00:00Z","body":"old, edited later"},
 {"user":{"login":"bob"},"created_at":"2026-11-12T00:00:00Z","body":"exactly at since"}]
EOF
fixture gh-comments-2 <<'EOF'
[{"user":{"login":"alice"},"created_at":"2026-11-12T09:30:00Z","body":"Answer: \"yes\"\nuse C:\\tmp\tok"}]
EOF
route GET "$GH/issues/1/comments?since=2026-11-12T00%3A00%3A00Z&*&page=1" 200 gh-comments
route GET "$GH/issues/1/comments?since=2026-11-12T00%3A00%3A00Z&*&page=2" 200 gh-comments-2
name="github comments: only newer than <since>, the body on one line"
trk github comments 1 2026-11-12T00:00:00Z
expect_code 0
expect_eq "alice${TAB}2026-11-12T09:30:00Z${TAB}Answer: \"yes\"\\nuse C:\\\\tmp\\tok"

fixture gh-label <<'EOF'
{"name":"regent-review","color":"6f42c1"}
EOF
fixture gh-labels-added <<'EOF'
[{"name":"regent"},{"name":"regent-working"}]
EOF
fixture not-found <<'EOF'
{"message":"Not Found"}
EOF
route GET "$GH/labels/regent-working" 404 not-found
route GET "$GH/labels/regent-review" 200 gh-label
route POST "$GH/labels" 201 gh-label
route POST "$GH/issues/1/labels" 200 gh-labels-added
route DELETE "$GH/issues/1/labels/regent-needs-human" 404 not-found
route DELETE "$GH/issues/1/labels/regent" 200 gh-labels-added
name="github label: a missing label is created, then added; removing an absent label is ok"
trk github label 1 +regent-working -regent-needs-human
expect_code 0
expect_log "CALL POST $GH/labels"
expect_log "CALL POST $GH/issues/1/labels"
expect_log "CALL DELETE $GH/issues/1/labels/regent-needs-human"
[ "$(jq -r .name "$LOG.data.0" 2>/dev/null)" = regent-working ] && ok || bad "label create body: $(cat "$LOG.data.0")"
[ "$(jq -c .labels "$LOG.data.1" 2>/dev/null)" = '["regent-working"]' ] && ok || bad "label add body: $(cat "$LOG.data.1")"
name="github label: an existing label is not created again"
trk github label 1 +regent-review -regent
expect_code 0
expect_nolog "CALL POST $GH/labels"
expect_log "CALL DELETE $GH/issues/1/labels/regent"

fixture gh-comment <<'EOF'
{"id":77,"created_at":"2026-11-17T10:00:00Z","body":"x"}
EOF
route POST "$GH/issues/1/comments" 201 gh-comment
name="github comment: the file as valid JSON, the created time printed"
trk github comment 1 "$T/comment.txt"
expect_code 0
expect_eq "2026-11-17T10:00:00Z"
check_posted 0 body
expect_log "HEADER -H Content-Type: application/json"

fixture gh-pulls-1 <<'EOF'
[{"number":10,"head":{"ref":"regent/1-first-issue"}},{"number":11,"head":{"ref":"feature/other"}}]
EOF
fixture gh-pulls-2 <<'EOF'
[{"number":12,"head":{"ref":"regent/3-tab-here"}},{"number":13,"head":{"ref":"regent/x-archive"},"title":"docs: archive x"}]
EOF
fixture gh-pulls-3 <<'EOF'
[{"number":14,"head":{"ref":"regent/y-archive"},"title":"feat: y"}]
EOF
route GET "$GH/pulls?state=open&*&page=1" 200 gh-pulls-1
route GET "$GH/pulls?state=open&*&page=2" 200 gh-pulls-2
route GET "$GH/pulls?state=open&*&page=3" 200 gh-pulls-3
name="github mr-open: open pull requests from branch_prefix, every page; the archive PR (x-archive, docs: archive x) left out, y-archive with another title counted"
trk github mr-open 1
expect_code 0
expect_eq 3

printf '## Goal\n\nShip "it" \\ now\tplease\n' > "$T/desc.md"
fixture gh-pr-new <<'EOF'
{"number":21,"html_url":"https://github.com/acme/app/pull/21","draft":true}
EOF
fixture gh-pr-open <<'EOF'
[{"number":20,"head":{"ref":"regent/1-old"},"draft":true,"node_id":"PR_node20","html_url":"https://github.com/acme/app/pull/20"}]
EOF
fixture gh-pr-20 <<'EOF'
{"number":20,"html_url":"https://github.com/acme/app/pull/20","draft":false}
EOF
fixture gh-graphql <<'EOF'
{"data":{"markPullRequestReadyForReview":{"pullRequest":{"number":20}}}}
EOF
route GET "$GH/pulls?state=open&head=acme%3Aregent%2F1-new&per_page=100" 200 empty-array
route GET "$GH/pulls?state=open&head=acme%3Aregent%2F1-old&per_page=100" 200 gh-pr-open
route POST "$GH/pulls" 201 gh-pr-new
route PATCH "$GH/pulls/20" 200 gh-pr-20
route POST "https://api.github.com/graphql" 200 gh-graphql
name="github mr-create: no open PR → POST a draft with head, base, title and the file as body"
trk github mr-create regent/1-new master "Draft: First issue" "$T/desc.md" --draft
expect_code 0
expect_eq "21${TAB}https://github.com/acme/app/pull/21"
expect_log "CALL POST $GH/pulls"
[ "$(jq -c '[.head, .base, .title, .draft]' "$LOG.data.0" 2>/dev/null)" = '["regent/1-new","master","Draft: First issue",true]' ] && ok \
  || bad "PR body: $(cat "$LOG.data.0")"
jq -j .body "$LOG.data.0" > "$T/posted" 2>/dev/null; cmp -s "$T/posted" "$T/desc.md" && ok || bad "PR description differs"
name="github mr-create: an open PR → PATCH its title and body"
trk github mr-create regent/1-old master "First issue" "$T/desc.md"
expect_code 0
expect_eq "20${TAB}https://github.com/acme/app/pull/20"
expect_log "CALL PATCH $GH/pulls/20"
expect_nolog "CALL POST $GH/pulls"
name="github mr-ready: a draft PR → GraphQL markPullRequestReadyForReview with its node id"
trk github mr-ready regent/1-old
expect_code 0
expect_eq "20${TAB}https://github.com/acme/app/pull/20"
expect_log "CALL POST https://api.github.com/graphql"
[ "$(jq -r .variables.id "$LOG.data.0" 2>/dev/null)" = PR_node20 ] && ok || bad "graphql body: $(cat "$LOG.data.0")"
jq -r .query "$LOG.data.0" 2>/dev/null | grep -q markPullRequestReadyForReview && ok || bad "graphql mutation"
name="github mr-ready: no open PR → nothing, exit 0"
trk github mr-ready regent/1-new
expect_code 0; expect_eq ""
name="github mr-create: a branch outside branch_prefix → exit 2, no call"
trk github mr-create feature/x master "T" "$T/desc.md"
expect_code 2; expect_nolog "CALL"
trk github mr-create regent/1-new master "T" "$T/desc.md" --ready; expect_code 2

name="github usage errors exit 2"
trk github; expect_code 2
trk github show abc; expect_code 2
trk github label 1 regent; expect_code 2
trk github comments 1 yesterday; expect_code 2
trk github frobnicate; expect_code 2

MAP="$T/github-401.map"; : > "$MAP"
fixture gh-401 <<'EOF'
{"message":"Bad credentials","documentation_url":"https://docs.github.com/rest"}
EOF
route GET "$GH/*" 401 gh-401
name="github 401: exit 1 with the ERROR line"
trk github list
expect_code 1
expect_err 'ERROR 401 {"message":"Bad credentials"'
[ -z "$out" ] && ok || bad "stdout not empty on an error"

# --- the GitHub Projects status (github.project, github.status_field — tracker-lib's status_move) ------------------
# the fake answers POST /graphql by the operation in the body: #project (the query), #add, #update
GQL='https://api.github.com/graphql'
MAP="$T/github-status.map"; : > "$MAP"
# GitHub's default Todo / In Progress / Done, and two options of the project's own for review and parked
OPTS_GH='[{"id":"o-todo","name":"Todo"},{"id":"o-prog","name":"In Progress"},{"id":"o-rev","name":"Ready for review"},{"id":"o-block","name":"Stuck"},{"id":"o-done","name":"Done"}]'
# projq [<current option id>|out] [nofield|errors]: the query's answer — the issue's item in project PVT_1 with that
# option (out: the issue only in another project); nofield: Status is no single-select field; errors: an error at
# another path beside the full data
projq() {
  jq -n --arg c "${1:-}" --arg x "${2:-}" --argjson os "$OPTS_GH" '
    {data: {owner: {projectV2: {id: "PVT_1", field: (if $x == "nofield" then {} else {id: "PVTSSF_1", name: "Status", options: $os} end)}},
            issue: {issue: {id: "I_node1", projectItems: {nodes: ([{id: "PVTI_other", project: {id: "PVT_9"}, fieldValueByName: {optionId: "x"}}]
              + (if $c == "out" then [] else [{id: "PVTI_1", project: {id: "PVT_1"},
                   fieldValueByName: (if $c == "" then null else {optionId: $c} end)}] end))}}}}}
    + (if $x == "errors" then {errors: [{type: "FORBIDDEN", path: ["issue", "issue", "projectItems", "nodes", 0], message: "no access to project 9"}]} else {} end)' \
    | fixture gh-proj-q
}
printf '{"data":{"addProjectV2ItemById":{"item":{"id":"PVTI_new"}}}}' | fixture gh-add
printf '{"data":{"updateProjectV2ItemFieldValue":{"projectV2Item":{"id":"PVTI_x"}}}}' | fixture gh-update
route GET "$GH/labels/*" 200 gh-label
route POST "$GH/issues/1/labels" 200 gh-labels-added
route DELETE "$GH/issues/1/labels/*" 200 gh-labels-added
route POST "$GQL#project" 200 gh-proj-q
route POST "$GQL#add" 200 gh-add
route POST "$GQL#update" 200 gh-update
# gqln <kind>: the number of GraphQL calls of <kind>; gqlbody <kind>: the request body of the last one
gqln() { grep -c "^CALL POST $GQL#$1\$" "$LOG"; }
gqlbody() {
  local n
  n=$(awk -v k="CALL POST $GQL#$1" '$0 == k { f = 1; next } /^CALL / { f = 0 } f && /^DATA / { n = $2 } END { print n }' "$LOG")
  [ -n "$n" ] && cat "$LOG.data.$n"
}
# gqlcalls <project> <add> <update>: exactly so many calls of each kind
gqlcalls() {
  [ "$(gqln project):$(gqln add):$(gqln update)" = "$1:$2:$3" ] && ok \
    || { bad "GraphQL calls project:add:update $(gqln project):$(gqln add):$(gqln update), expected $1:$2:$3"; sed 's/^/      log: /' "$LOG"; }
}
ghconf() { conf "tracker = github" "tracker.project = acme/app" "label = regent" "github.project = orgs/acme/5" "$@"; }

name="github status: each runner label → its option; the issue not in the project → add, then update (one query)"
ghconf "status.review = Ready for review" "status.parked = Stuck"
projq out
for pair in regent-working:o-prog regent-spec-review:o-rev regent-review:o-rev regent-needs-human:o-block regent-failed:o-block; do
  trk github label 1 -regent "+${pair%%:*}"
  expect_code 0; gqlcalls 1 1 1
  [ "$(gqlbody update | jq -c .variables)" = "{\"p\":\"PVT_1\",\"i\":\"PVTI_new\",\"f\":\"PVTSSF_1\",\"o\":\"${pair#*:}\"}" ] \
    && ok || bad "update for ${pair%%:*}: $(gqlbody update)"
done
[ "$(gqlbody add | jq -c .variables)" = '{"p":"PVT_1","c":"I_node1"}' ] && ok || bad "add: $(gqlbody add)"
[ "$(gqlbody project | jq -c .variables)" = '{"o":"acme","n":5,"f":"Status","ro":"acme","rn":"app","i":1}' ] \
  && ok || bad "query variables: $(gqlbody project)"
gqlbody project | jq -r .query | grep -q 'owner: organization(login: $o) { projectV2(number: $n) { id field(name: $f)' \
  && ok || bad "query: $(gqlbody project)"
gqlbody project | jq -r .query | grep -q 'repository(owner: $ro, name: $rn) { issue(number: $i) { id projectItems' \
  && ok || bad "query: the issue part"
expect_log "CALL DELETE $GH/issues/1/labels/regent"
expect_nolog "UNMATCHED"
name="github status: the issue in the project with another option → update only; no option yet → update"
projq o-todo
trk github label 1 +regent-working
expect_code 0; gqlcalls 1 0 1
[ "$(gqlbody update | jq -r '.variables | "\(.i) \(.o)"')" = "PVTI_1 o-prog" ] && ok || bad "update: $(gqlbody update)"
projq ""
trk github label 1 +regent-working
expect_code 0; gqlcalls 1 0 1
name="github status: the item already at the option → no mutation"
projq o-prog
trk github label 1 +regent-working
expect_code 0; gqlcalls 1 0 0
[ -z "$errout" ] && ok || bad "stderr not empty"
name="github status: candidate order beats the field's, case-insensitive name, an option id"
ghconf "status.working = Nope, o-done, In Progress" "status.review = ready FOR review"
projq out
trk github label 1 +regent-working; expect_code 0
[ "$(gqlbody update | jq -r .variables.o)" = o-done ] && ok || bad "an option id: $(gqlbody update)"
trk github label 1 +regent-review; expect_code 0
[ "$(gqlbody update | jq -r .variables.o)" = o-rev ] && ok || bad "a name: $(gqlbody update)"
name="github status: no candidate is an option (the default review, parked against GitHub's defaults) → the WARN, exit 0, no mutation"
ghconf
trk github label 1 +regent-needs-human
expect_code 0; gqlcalls 1 0 0
expect_err "WARN status.parked: none of 'Blocked,On Hold' is an option of field Status in project orgs/acme/5 — labels only"
trk github label 1 +regent-review
expect_code 0; gqlcalls 1 0 0
expect_err "WARN status.review: none of 'Review,In Review,Code Review' is an option of field Status in project orgs/acme/5"
name="github status: no single-select field of github.status_field → the WARN naming it, exit 0"
ghconf "github.status_field = Stage"
projq out nofield
trk github label 1 +regent-working
expect_code 0; gqlcalls 1 0 0
expect_err "WARN status.working: none of 'Doing,In Progress' is an option of field Stage in project orgs/acme/5 (no single-select field of that name there) — labels only"
[ "$(gqlbody project | jq -r .variables.f)" = Stage ] && ok || bad "field variable"
name="github status: an error at another path (another project's item) beside what is needed → used, the move made"
ghconf
projq out errors
trk github label 1 +regent-working
expect_code 0; gqlcalls 1 1 1
name="github status: a user's project by its URL (a view, a trailing slash) → user(login:)"
ghconf; conf "tracker = github" "tracker.project = acme/app" "label = regent" "github.project = https://github.com/users/alice/projects/3/views/2/"
projq out
trk github label 1 +regent-working
expect_code 0; gqlcalls 1 1 1
[ "$(gqlbody project | jq -c '.variables | [.o, .n]')" = '["alice",3]' ] && ok || bad "user project variables"
gqlbody project | jq -r .query | grep -q 'owner: user(login: $o)' && ok || bad "user root: $(gqlbody project)"
name="github status: github.project empty → no GraphQL call at all; off; no added runner label"
conf "tracker = github" "tracker.project = acme/app" "label = regent"
trk github label 1 +regent-working
expect_code 0; expect_nolog "graphql"; expect_log "CALL POST $GH/issues/1/labels"
ghconf "status.working = off"
trk github label 1 +regent-working
expect_code 0; expect_nolog "graphql"
ghconf
trk github label 1 +regent-approved -regent
expect_code 0; expect_nolog "graphql"
name="github status: the project not readable (null, a NOT_FOUND error) → the WARN with the reason, exit 0, no mutation"
printf '%s' '{"data":{"owner":{"projectV2":null},"issue":{"issue":{"id":"I_node1","projectItems":{"nodes":[]}}}},"errors":[{"type":"NOT_FOUND","path":["owner","projectV2"],"message":"Could not resolve to a ProjectV2 with the number 5."}]}' \
  | fixture gh-proj-q
trk github label 1 +regent-working
expect_code 0; gqlcalls 1 0 0
expect_err "WARN status.working: none of 'Doing,In Progress' is an option of field Status in project orgs/acme/5 (the project is not readable: Could not resolve to a ProjectV2 with the number 5.) — labels only"
name="github status: the issue missing in the answer → exit 1 with the ERROR line; the query's HTTP error → exit 1"
projq out
jq '.data.issue.issue = null | .errors = [{type: "NOT_FOUND", path: ["issue", "issue"], message: "Could not resolve to an Issue with the number of 1."}]' \
  "$FX/gh-proj-q" > "$FX/gh-proj-q.tmp" && mv "$FX/gh-proj-q.tmp" "$FX/gh-proj-q"
trk github label 1 +regent-working
expect_code 1; gqlcalls 1 0 0
expect_err "ERROR 200 Could not resolve to an Issue with the number of 1."
printf '{"message":"Bad credentials"}' | fixture gh-401b
{ grep -v '#project' "$MAP"; printf 'POST\t%s\t401\t%s\n' "$GQL#project" "$FX/gh-401b"; } > "$T/github-status-401.map"
KEEP_MAP=$MAP; MAP="$T/github-status-401.map"
trk github label 1 +regent-working
expect_code 1; expect_err 'ERROR 401 {"message":"Bad credentials"}'
MAP=$KEEP_MAP
name="github status: a mutation's error → exit 1 with the first message, the token masked"
projq out
printf '{"data":{"addProjectV2ItemById":null},"errors":[{"type":"FORBIDDEN","message":"Resource not accessible for %s"}]}' "$TOKEN" | fixture gh-add
trk github label 1 +regent-working
expect_code 1; gqlcalls 1 1 0
expect_err "ERROR 200 Resource not accessible for ***"
printf '{"data":{"addProjectV2ItemById":{"item":{"id":"PVTI_new"}}}}' | fixture gh-add
printf '{"data":{"updateProjectV2ItemFieldValue":null},"errors":[{"message":"The option does not exist"}]}' | fixture gh-update
trk github label 1 +regent-working
expect_code 1; gqlcalls 1 1 1
expect_err "ERROR 200 The option does not exist"
printf '{"data":{"updateProjectV2ItemFieldValue":{"projectV2Item":{"id":"PVTI_x"}}}}' | fixture gh-update

name="github status-check (doctor): one query without the issue; ok, off, none per state; todo when set"
W="an option of field Status in project orgs/acme/5"
ghconf "status.todo = todo" "status.review = off"
projq out
trk github status-check
expect_code 0
expect_eq "todo${TAB}ok${TAB}Todo${TAB}$W
working${TAB}ok${TAB}In Progress${TAB}$W
review${TAB}off${TAB}${TAB}$W
parked${TAB}none${TAB}Blocked,On Hold${TAB}$W"
gqlcalls 1 0 0
[ "$(gqlbody project | jq -c .variables)" = '{"o":"acme","n":5,"f":"Status"}' ] && ok || bad "variables: $(gqlbody project)"
gqlbody project | jq -r .query | grep -q repository && bad "the issue part in the doctor's query" || ok
name="github status-check: the project not readable / no such field → exit 1 with the ERROR line; github.project empty → nothing"
printf '%s' '{"data":{"owner":null},"errors":[{"type":"INSUFFICIENT_SCOPES","message":"Your token has not been granted the required scopes"}]}' | fixture gh-proj-q
trk github status-check
expect_code 1; expect_err "ERROR 200 Your token has not been granted the required scopes"
projq out nofield
trk github status-check
expect_code 1; expect_err "ERROR 200 project orgs/acme/5 has no single-select field 'Status' (github.status_field)"
conf "tracker = github" "tracker.project = acme/app" "label = regent"
trk github status-check
expect_code 0; expect_eq ""; expect_nolog "CALL"

name="github create with status.todo: the new issue joins the project with the option (query, add, update)"
printf '{"number":78,"node_id":"I_new78","html_url":"https://github.com/acme/app/issues/78"}' | fixture gh-issue-node
route POST "$GH/issues" 201 gh-issue-node
projq out
ghconf "status.todo = Backlog, todo"
trk github create "T" "$T/comment.txt" ""
expect_code 0; expect_eq 78; gqlcalls 1 1 1
[ "$(gqlbody add | jq -r .variables.c)" = I_new78 ] && ok || bad "add: $(gqlbody add)"
[ "$(gqlbody update | jq -r '.variables | "\(.i) \(.o)"')" = "PVTI_new o-todo" ] && ok || bad "update: $(gqlbody update)"
gqlbody project | jq -r .query | grep -q repository && bad "the issue part in create's query" || ok
[ -z "$errout" ] && ok || bad "stderr not empty"
name="github create with status.todo not an option → the WARN, created, no mutation"
ghconf "status.todo = Backlog"
trk github create "T" "$T/comment.txt" ""
expect_code 0; expect_eq 78; gqlcalls 1 0 0
expect_err "WARN status.todo: none of 'Backlog' is an option of field Status in project orgs/acme/5 — the new issue is not in the project"
name="github create: the add refused / the project not readable → the WARN, created (exit 0)"
ghconf "status.todo = Todo"
printf '{"data":{"addProjectV2ItemById":null},"errors":[{"message":"Content already belongs to another owner"}]}' | fixture gh-add
trk github create "T" "$T/comment.txt" ""
expect_code 0; expect_eq 78; gqlcalls 1 1 0
expect_err "WARN status.todo: not set on the new issue in project orgs/acme/5 — ERROR 200 Content already belongs to another owner"
printf '{"data":{"addProjectV2ItemById":{"item":{"id":"PVTI_new"}}}}' | fixture gh-add
printf '%s' '{"data":{"owner":{"projectV2":null}},"errors":[{"message":"Could not resolve to a ProjectV2 with the number 5."}]}' | fixture gh-proj-q
trk github create "T" "$T/comment.txt" ""
expect_code 0; expect_eq 78; gqlcalls 1 0 0
expect_err "WARN status.todo: project orgs/acme/5 is not readable (Could not resolve to a ProjectV2 with the number 5.) — the new issue is not in it"
name="github create: status.todo empty, or github.project empty → no GraphQL call"
projq out
ghconf
trk github create "T" "$T/comment.txt" ""
expect_code 0; expect_eq 78; expect_nolog "graphql"
conf "tracker = github" "tracker.project = acme/app" "label = regent" "status.todo = Todo"
trk github create "T" "$T/comment.txt" ""
expect_code 0; expect_eq 78; expect_nolog "graphql"
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice,bob"

# ======================================== GitLab ========================================================
MAP="$T/gitlab.map"; : > "$MAP"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent" \
  "allowed_authors = alice,bob"
GL='https://git.example.com/api/v4/projects/group%2Fsub%2Fapp'

fixture gl-issues-1 <<'EOF'
[{"iid":5,"state":"opened","title":"Fix login","author":{"username":"alice"},"created_at":"2026-11-10T10:00:00.123Z","updated_at":"2026-11-13T07:00:00.000Z",
  "labels":["regent","priority:high"],"issue_type":"incident"},
 {"iid":6,"state":"opened","title":"Not opted in","author":{"username":"bob"},"created_at":"2026-11-10T11:00:00.000Z",
  "labels":["bug"]}]
EOF
fixture gl-issues-2 <<'EOF'
[{"iid":7,"state":"opened","title":"Two\tcolumns\r\nand lines","author":{"username":"bob"},"created_at":"2026-11-11T09:00:00.000Z",
  "labels":["regent"]}]
EOF
route GET "$GL/issues?state=opened&labels=regent&*&page=1" 200 gl-issues-1
route GET "$GL/issues?state=opened&labels=regent&*&page=2" 200 gl-issues-2

name="gitlab list: two pages, an issue without the label left out, the project path URL-encoded; issue_type as the native column (absent: empty)"
trk gitlab list
expect_code 0
expect_eq "5${TAB}alice${TAB}regent,priority:high${TAB}2026-11-10T10:00:00.123Z${TAB}Fix login${TAB}2026-11-13T07:00:00.000Z${TAB}incident
7${TAB}bob${TAB}regent${TAB}2026-11-11T09:00:00.000Z${TAB}Two columns  and lines${TAB}2026-11-11T09:00:00.000Z${TAB}"
expect_log "CALL GET $GL/issues?state=opened&labels=regent&order_by=created_at&sort=asc&per_page=2&page=2"
expect_log "HEADER PRIVATE-TOKEN: $TOKEN"
expect_nolog "UNMATCHED"

fixture gl-issue-5 <<'EOF'
{"iid":5,"title":"Fix login","description":null}
EOF
route GET "$GL/issues/5" 200 gl-issue-5
name="gitlab show: a null description is an empty body"
trk gitlab show 5
expect_code 0
expect_eq "Fix login"   # the trailing blank line and empty body are cut by $(…)
[ "$(cd "$P" && PATH="$T/bin:$PATH" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_TRACKER_TOKEN="$TOKEN" FAKE_MAP="$MAP" \
  FAKE_LOG="$LOG" "$BASH" "$TRK/tracker-gitlab.sh" show 5 | wc -l | tr -d ' ')" = 3 ] && ok || bad "not title + blank + body lines"

fixture gl-notes-1 <<'EOF'
[{"author":{"username":"alice"},"created_at":"2026-11-12T08:00:00.000Z","system":false,"body":"before"},
 {"author":{"username":"regent-bot"},"created_at":"2026-11-12T10:00:00.000Z","system":true,"body":"added ~regent label"}]
EOF
fixture gl-notes-2 <<'EOF'
[{"author":{"username":"bob"},"created_at":"2026-11-12T11:00:00.000+01:00","system":false,"body":"Use \"B\"\\C\nnow"}]
EOF
route GET "$GL/issues/5/notes?*&page=1" 200 gl-notes-1
route GET "$GL/issues/5/notes?*&page=2" 200 gl-notes-2
name="gitlab comments: newer than <since>, system notes left out, an offset time compared in UTC"
trk gitlab comments 5 2026-11-12T09:00:00Z
expect_code 0
expect_eq "bob${TAB}2026-11-12T11:00:00.000+01:00${TAB}Use \"B\"\\\\C\\nnow"
trk gitlab comments 5 2026-11-12T10:00:00Z
expect_eq ""

fixture gl-label <<'EOF'
{"id":1,"name":"regent-review"}
EOF
fixture gl-issue-updated <<'EOF'
{"iid":5,"labels":["regent","regent-working"]}
EOF
# the project's labels, three pages of two (REGENT_TRACKER_PAGE_SIZE=2): Doing on page 2, Blocked on page 3
fixture gl-labels-1 <<'EOF'
[{"id":1,"name":"In Progress"},{"id":2,"name":"To Do"}]
EOF
fixture gl-labels-2 <<'EOF'
[{"id":21,"name":"Doing"},{"id":22,"name":"workflow::review"}]
EOF
fixture gl-labels-3 <<'EOF'
[{"id":23,"name":"Blocked"}]
EOF
GLL="$GL/labels?include_ancestor_groups=true"
route GET "$GL/labels/regent-working" 404 not-found
route GET "$GL/labels/regent-review" 200 gl-label
route GET "$GLL&*&page=1" 200 gl-labels-1
route GET "$GLL&*&page=2" 200 gl-labels-2
route GET "$GLL&*&page=3" 200 gl-labels-3
route POST "$GL/labels" 201 gl-label
route PUT "$GL/issues/5" 200 gl-issue-updated
name="gitlab label: a missing label is created, then one PUT adds and removes"
trk gitlab label 5 +regent-working -regent-needs-human
expect_code 0
expect_log "CALL POST $GL/labels"
[ "$(jq -r '.name + " " + .color' "$LOG.data.0" 2>/dev/null)" = "regent-working #6f42c1" ] && ok || bad "label create body: $(cat "$LOG.data.0")"
[ "$(jq -c . "$LOG.data.1" 2>/dev/null)" = '{"add_labels":"regent-working","remove_labels":"regent-needs-human"}' ] && ok \
  || bad "PUT body: $(cat "$LOG.data.1")"
name="gitlab label: an existing label is not created; a removal alone is one PUT"
trk gitlab label 5 +regent-review
expect_code 0
expect_nolog "CALL POST $GL/labels"
trk gitlab label 5 -regent-working
expect_code 0
expect_nolog "CALL GET"
[ "$(jq -c . "$LOG.data.0" 2>/dev/null)" = '{"remove_labels":"regent-working"}' ] && ok || bad "PUT body: $(cat "$LOG.data.0")"

# the board column label moves with the runner's state (tracker-lib's status_move; status.working / .review / .parked
# default Doing,In Progress · Review,In Review,Code Review · Blocked,On Hold) — the shared logic is tested in "status"
KEEP_MAP=$MAP; MAP="$T/gitlab-status.map"; : > "$MAP"
route GET "$GL/labels/regent-*" 200 gl-label
route GET "$GLL&*&page=1" 200 gl-labels-1
route GET "$GLL&*&page=2" 200 gl-labels-2
route GET "$GLL&*&page=3" 200 gl-labels-3
route PUT "$GL/issues/5" 200 gl-issue-updated
# carries <labels JSON>: the labels the issue has after the label PUT (the PUT's answer)
carries() { printf '{"iid":5,"labels":%s}' "$1" | fixture gl-issue-updated; }
# glput <n> <body>: exactly <n> PUTs, the last request body is <body>
glput() {
  local d
  d=$(grep '^DATA ' "$LOG" | tail -n 1 | cut -d' ' -f2)
  [ "$(grep -c "^CALL PUT $GL/issues/5\$" "$LOG")" = "$1" ] && [ "$(jq -c . "$LOG.data.$d" 2>/dev/null)" = "$2" ] \
    && ok || { bad "not $1 PUTs ending in $2"; sed 's/^/      log: /' "$LOG"; }
}
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent" \
  "status.review = workflow::review"
carries '["regent"]'
name="gitlab label: each runner label adds its state's label (the listing paged, the match on page 2, a scoped label)"
for pair in regent-working:Doing regent-spec-review:workflow::review regent-review:workflow::review \
            regent-needs-human:Blocked regent-failed:Blocked; do
  trk gitlab label 5 -regent-working "+${pair%%:*}"
  expect_code 0; glput 2 "{\"add_labels\":\"${pair#*:}\"}"
  [ "$(grep -c "^CALL GET $GLL&per_page=2&page=" "$LOG")" = 3 ] && ok || bad "listing calls for ${pair%%:*}"
done
expect_nolog "UNMATCHED"
name="gitlab label: the other states' labels the issue carries are removed, ones it lacks not sent"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent" \
  "status.review = workflow::review" "status.todo = To Do"
carries '["regent","To Do","Blocked","regent-working"]'
trk gitlab label 5 +regent-working -regent-needs-human
expect_code 0; glput 2 '{"add_labels":"Doing","remove_labels":"Blocked,To Do"}'
name="gitlab label: every carried label matching any candidate goes — a working candidate that is not the resolved one"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent" \
  "status.review = workflow::review"
carries '["regent","In Progress","Doing"]'
trk gitlab label 5 +regent-review
expect_code 0; glput 2 '{"add_labels":"workflow::review","remove_labels":"Doing,In Progress"}'
name="gitlab label: a second candidate of the target state the issue carries is removed"
carries '["regent","In Progress"]'
trk gitlab label 5 +regent-working
expect_code 0; glput 2 '{"add_labels":"Doing","remove_labels":"In Progress"}'
carries '["regent","In Progress","Doing"]'
trk gitlab label 5 +regent-working
expect_code 0; glput 2 '{"remove_labels":"In Progress"}'
name="gitlab label: the issue carries the target and another state's label → a PUT that only removes"
carries '["regent","Doing","workflow::review"]'
trk gitlab label 5 +regent-working
expect_code 0; glput 2 '{"remove_labels":"workflow::review"}'
name="gitlab label: the issue carries the target and no other status label → no second PUT"
carries '["regent","Doing"]'
trk gitlab label 5 +regent-working
expect_code 0; glput 1 '{"add_labels":"regent-working"}'
name="gitlab label: case-insensitive name, scoped name, numeric id; candidate order wins"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent" \
  "status.working = doing" "status.review = WORKFLOW::Review" "status.parked = Nope, 23, Doing"
carries '["regent"]'
trk gitlab label 5 +regent-working; expect_code 0; glput 2 '{"add_labels":"Doing"}'
trk gitlab label 5 +regent-review; expect_code 0; glput 2 '{"add_labels":"workflow::review"}'
trk gitlab label 5 +regent-failed; expect_code 0; glput 2 '{"add_labels":"Blocked"}'
name="gitlab label: off → labels only, no listing"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent" \
  "status.working = off"
trk gitlab label 5 +regent-working
expect_code 0; expect_nolog "$GLL"; glput 1 '{"add_labels":"regent-working"}'
name="gitlab label: no added runner label → no listing, one PUT"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent"
trk gitlab label 5 -regent-working
expect_code 0; expect_nolog "$GLL"; glput 1 '{"remove_labels":"regent-working"}'
trk gitlab label 5 +regent-approved
expect_code 0; expect_nolog "$GLL"; glput 1 '{"add_labels":"regent-approved"}'
name="gitlab label: no candidate is a project label → the WARN, exit 0, no status label created"
trk gitlab label 5 +regent-review
expect_code 0
expect_err "WARN status.review: none of 'Review,In Review,Code Review' is a label of project group/sub/app — labels only"
expect_nolog "CALL POST"; expect_nolog "$GL/labels/Review"; glput 1 '{"add_labels":"regent-review"}'
name="gitlab label: the status PUT or the listing refused → exit 1 with the ERROR line"
# a curl in front of the fake: the second PUT answers from $FAKE_MAP2
mkdir -p "$T/bin2"
printf '#!/bin/bash\nc=$(cat "$FAKE_CNT" 2>/dev/null || echo 0)\ncase " $* " in *" -X PUT "*) c=$((c + 1)); echo "$c" > "$FAKE_CNT" ;; esac\n[ "$c" -lt 2 ] || FAKE_MAP=$FAKE_MAP2\nexec "%s" "$@"\n' \
  "$T/bin/curl" > "$T/bin2/curl"
chmod +x "$T/bin2/curl"
printf '{"message":"403 Forbidden"}' | fixture gl-403
export FAKE_MAP2="$T/gitlab-status-403.map" FAKE_CNT="$T/put.count"
{ grep -v '^PUT' "$MAP"; printf 'PUT\t%s\t403\t%s\n' "$GL/issues/5" "$FX/gl-403"; } > "$FAKE_MAP2"
rm -f "$FAKE_CNT"; FAKE_BIN="$T/bin2" trk gitlab label 5 +regent-working
expect_code 1; expect_err 'ERROR 403 {"message":"403 Forbidden"}'
[ "$(cat "$FAKE_CNT")" = 2 ] && ok || bad "not the second PUT that failed"
unset FAKE_MAP2 FAKE_CNT
grep -v 'page=2' "$MAP" > "$T/gitlab-status-401.map"; MAP="$T/gitlab-status-401.map"
route GET "$GLL&*&page=2" 401 gl-403
trk gitlab label 5 +regent-working
expect_code 1; expect_err "ERROR 401"; glput 1 '{"add_labels":"regent-working"}'
MAP="$T/gitlab-status.map"

name="gitlab status-check (doctor): the listing; ok, off, none per state; todo only when set"
W="a label of project group/sub/app"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent"
trk gitlab status-check
expect_code 0
expect_eq "working${TAB}ok${TAB}Doing${TAB}$W
review${TAB}none${TAB}Review,In Review,Code Review${TAB}$W
parked${TAB}ok${TAB}Blocked${TAB}$W"
[ "$(grep -c '^CALL' "$LOG")" = 3 ] && ok || bad "not the three pages only"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent" \
  "status.todo = 2" "status.working = off" "status.review = workflow::review"
trk gitlab status-check
expect_code 0
expect_eq "todo${TAB}ok${TAB}To Do${TAB}$W
working${TAB}off${TAB}${TAB}$W
review${TAB}ok${TAB}workflow::review${TAB}$W
parked${TAB}ok${TAB}Blocked${TAB}$W"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent"
MAP=$KEEP_MAP; carries '["regent","regent-working"]'

fixture gl-note <<'EOF'
{"id":99,"created_at":"2026-11-17T10:00:00.000Z","body":"x"}
EOF
route POST "$GL/issues/5/notes" 201 gl-note
name="gitlab comment: the file as valid JSON, the created time printed"
trk gitlab comment 5 "$T/comment.txt"
expect_code 0
expect_eq "2026-11-17T10:00:00.000Z"
check_posted 0 body

fixture gl-mrs-1 <<'EOF'
[{"iid":1,"source_branch":"regent/5-fix-login"},{"iid":2,"source_branch":"regent/7-two"}]
EOF
fixture gl-mrs-2 <<'EOF'
[{"iid":3,"source_branch":"feat/manual"},{"iid":4,"source_branch":"regent/x-archive","title":"docs: archive x"}]
EOF
fixture gl-mrs-3 <<'EOF'
[{"iid":5,"source_branch":"regent/y-archive","title":"fix: y"}]
EOF
route GET "$GL/merge_requests?state=opened&*&page=1" 200 gl-mrs-1
route GET "$GL/merge_requests?state=opened&*&page=2" 200 gl-mrs-2
route GET "$GL/merge_requests?state=opened&*&page=3" 200 gl-mrs-3
name="gitlab mr-open: open merge requests from branch_prefix, every page; the archive MR left out, y-archive with another title counted"
trk gitlab mr-open 5
expect_code 0
expect_eq 3

fixture gl-mr-new <<'EOF'
{"iid":31,"web_url":"https://git.example.com/group/sub/app/-/merge_requests/31"}
EOF
fixture gl-mr-open <<'EOF'
[{"iid":30,"source_branch":"regent/5-old","title":"Draft: Fix login","draft":true,
  "web_url":"https://git.example.com/group/sub/app/-/merge_requests/30"}]
EOF
fixture gl-mr-30 <<'EOF'
{"iid":30,"web_url":"https://git.example.com/group/sub/app/-/merge_requests/30"}
EOF
route GET "$GL/merge_requests?state=opened&source_branch=regent%2F5-new&per_page=100" 200 empty-array
route GET "$GL/merge_requests?state=opened&source_branch=regent%2F5-old&per_page=100" 200 gl-mr-open
route POST "$GL/merge_requests" 201 gl-mr-new
route PUT "$GL/merge_requests/30" 200 gl-mr-30
name="gitlab mr-create --draft: no open MR → POST with the Draft: prefix and the file as description"
trk gitlab mr-create regent/5-new main "Fix login" "$T/desc.md" --draft
expect_code 0
expect_eq "31${TAB}https://git.example.com/group/sub/app/-/merge_requests/31"
[ "$(jq -c '[.source_branch, .target_branch, .title]' "$LOG.data.0" 2>/dev/null)" = '["regent/5-new","main","Draft: Fix login"]' ] && ok \
  || bad "MR body: $(cat "$LOG.data.0")"
jq -j .description "$LOG.data.0" > "$T/posted" 2>/dev/null; cmp -s "$T/posted" "$T/desc.md" && ok || bad "MR description differs"
name="gitlab mr-create: an open MR (opened by a push option) → PUT title and description"
trk gitlab mr-create regent/5-old main "Fix login" "$T/desc.md"
expect_code 0
expect_log "CALL PUT $GL/merge_requests/30"
expect_nolog "CALL POST $GL/merge_requests"
[ "$(jq -r .title "$LOG.data.0" 2>/dev/null)" = "Fix login" ] && ok || bad "PUT body: $(cat "$LOG.data.0")"
name="gitlab mr-ready: the Draft: prefix dropped from the title"
trk gitlab mr-ready regent/5-old
expect_code 0
expect_eq "30${TAB}https://git.example.com/group/sub/app/-/merge_requests/30"
[ "$(jq -c . "$LOG.data.0" 2>/dev/null)" = '{"title":"Fix login"}' ] && ok || bad "ready body: $(cat "$LOG.data.0")"
name="gitlab mr-ready: no open MR → nothing"
trk gitlab mr-ready regent/5-new; expect_code 0; expect_eq ""

name="gitlab without tracker.host: exit 2"
conf "tracker = gitlab" "tracker.project = group/app"
trk gitlab list; expect_code 2
expect_err "tracker.host"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/sub/app" "label = regent"

MAP="$T/gitlab-401.map"; : > "$MAP"
fixture gl-401 <<'EOF'
{"message":"401 Unauthorized"}
EOF
route GET "$GL/*" 401 gl-401
name="gitlab 401: exit 1 with the ERROR line"
trk gitlab list
expect_code 1
expect_err 'ERROR 401 {"message":"401 Unauthorized"}'

# ======================================== Trello ========================================================
MAP="$T/trello.map"; : > "$MAP"
conf "tracker = trello" "tracker.project = brd1" "label = regent"
TR='https://api.trello.com/1'
AUTH="key=$TRELLO_KEY&token=$TOKEN"
# card ids: the first 8 hex digits are the creation epoch (2026-11-16 00:00 UTC = 1794787200)
cid() { printf '%08x%s' "$1" "$2"; }
A=$(cid $((1794787200 - 4 * 86400 + 36000)) 00000000000000a1)   # 2026-11-12T10:00:00Z
B=$(cid $((1794787200 - 4 * 86400 + 39600)) 00000000000000b2)   # 2026-11-12T11:00:00Z
C=$(cid $((1794787200 - 6 * 86400 + 36000)) 00000000000000c3)   # 2026-11-10T10:00:00Z
D=$(cid $((1794787200 - 6 * 86400 + 39600)) 00000000000000d4)   # 2026-11-10T11:00:00Z

fixture tr-cards-1 <<EOF
[{"id":"$B","shortLink":"BbBb2222","name":"Closed card","closed":true,"labels":[{"name":"regent"}],"actions":[]},
 {"id":"$A","shortLink":"AaAa1111","name":"Card A","closed":false,"dateLastActivity":"2026-11-14T12:00:00.000Z","labels":[{"name":"regent"},{"name":"size:S"}],
  "actions":[{"type":"createCard","memberCreator":{"username":"alice"}}]}]
EOF
fixture tr-cards-2 <<EOF
[{"id":"$D","shortLink":"DdDd4444","name":"No label","closed":false,"labels":[],"actions":[]},
 {"id":"$C","shortLink":"CcCc3333","name":"Card\\tC\\nsecond line","closed":false,"labels":[{"name":"regent"}],
  "actions":[{"type":"createCard","memberCreator":{"username":"bob"}}]}]
EOF
route GET "$TR/boards/brd1/cards?fields=*&limit=2&key=*" 200 tr-cards-1
route GET "$TR/boards/brd1/cards?fields=*&limit=2&before=$A&key=*" 200 tr-cards-2
route GET "$TR/boards/brd1/cards?fields=*&limit=2&before=$C&key=*" 200 empty-array

name="trello list: two pages, closed cards and cards without the label left out, author from createCard; the native column always empty"
trk trello list
expect_code 0
expect_eq "CcCc3333${TAB}bob${TAB}regent${TAB}2026-11-10T10:00:00Z${TAB}Card C second line${TAB}2026-11-10T10:00:00Z${TAB}
AaAa1111${TAB}alice${TAB}regent,size:S${TAB}2026-11-12T10:00:00Z${TAB}Card A${TAB}2026-11-14T12:00:00.000Z${TAB}"
expect_log "&actions=createCard&action_memberCreator_fields=username&limit=2&before=$A&$AUTH"
expect_nolog "UNMATCHED"

fixture tr-card <<'EOF'
{"id":"x","name":"Card A","desc":"Do the thing.\n\nCarefully."}
EOF
route GET "$TR/cards/AaAa1111?fields=name,desc&key=*" 200 tr-card
name="trello show: name, blank line, description"
trk trello show AaAa1111
expect_code 0
expect_eq "Card A

Do the thing.

Carefully."

fixture tr-comments <<'EOF'
[{"type":"commentCard","date":"2026-11-12T09:30:00.000Z","memberCreator":{"username":"alice"},
  "data":{"text":"Yes: \"A\"\nnot \\B\tok"}},
 {"type":"commentCard","date":"2026-11-12T00:00:00.000Z","memberCreator":{"username":"bob"},"data":{"text":"at since"}}]
EOF
route GET "$TR/cards/AaAa1111/actions?filter=commentCard&since=2026-11-12T00%3A00%3A00Z&limit=1000&key=*" 200 tr-comments
name="trello comments: commentCard actions newer than <since>"
trk trello comments AaAa1111 2026-11-12T00:00:00Z
expect_code 0
expect_eq "alice${TAB}2026-11-12T09:30:00.000Z${TAB}Yes: \"A\"\\nnot \\\\B\\tok"

fixture tr-labels <<'EOF'
[{"id":"lab1","name":"regent","color":"green"},{"id":"lab2","name":"regent-needs-human","color":"red"}]
EOF
fixture tr-card-labels <<'EOF'
{"id":"x","idLabels":["lab1","lab2"],"idList":"lst-todo"}
EOF
fixture tr-board-lists <<'EOF'
[{"id":"lst-todo","name":"To Do"},{"id":"lst-doing","name":"In Progress"},{"id":"lst-rev","name":"Code Review"},
 {"id":"lst-block","name":"Blocked"}]
EOF
fixture tr-label-new <<'EOF'
{"id":"lab3","name":"regent-working","color":"purple"}
EOF
route GET "$TR/boards/brd1/labels?fields=name,color&limit=1000&key=*" 200 tr-labels
route GET "$TR/cards/AaAa1111?fields=idLabels,idList&key=*" 200 tr-card-labels
route GET "$TR/boards/brd1/lists?filter=open&fields=id,name&key=*" 200 tr-board-lists
route PUT "$TR/cards/AaAa1111?key=*" 200 tr-card-labels
route POST "$TR/boards/brd1/labels?key=*" 200 tr-label-new
route POST "$TR/cards/AaAa1111/idLabels?key=*" 200 tr-card-labels
route DELETE "$TR/cards/AaAa1111/idLabels/lab2?key=*" 200 empty-array
name="trello label: a missing board label is created and added; a label not on the card is not removed"
trk trello label AaAa1111 +regent-working -regent-needs-human -regent-failed
expect_code 0
expect_log "CALL POST $TR/boards/brd1/labels?$AUTH"
expect_log "CALL DELETE $TR/cards/AaAa1111/idLabels/lab2?$AUTH"
[ "$(jq -r .name "$LOG.data.0" 2>/dev/null)" = regent-working ] && ok || bad "label create body: $(cat "$LOG.data.0")"
[ "$(jq -c . "$LOG.data.1" 2>/dev/null)" = '{"value":"lab3"}' ] && ok || bad "card label body: $(cat "$LOG.data.1")"
expect_nolog "regent-failed"
name="trello label: a label already on the card is not added again"
trk trello label AaAa1111 +regent
expect_code 0
expect_nolog "CALL POST"
expect_nolog "/lists"
expect_nolog "CALL PUT"

# the card moves with the runner's state (tracker-lib's status_move; status.working / .review / .parked default
# Doing,In Progress · Review,In Review,Code Review · Blocked,On Hold) — the shared logic is tested in "status" below
# moved <list id>: the last request body is the move to that list, at the top
moved() {
  local n
  n=$(grep '^DATA ' "$LOG" | tail -n 1 | cut -d' ' -f2)
  grep -qF "CALL PUT $TR/cards/AaAa1111?$AUTH" "$LOG" && [ "$(jq -c . "$LOG.data.$n" 2>/dev/null)" = "{\"idList\":\"$1\",\"pos\":\"top\"}" ] \
    && ok || { bad "not moved to $1"; sed 's/^/      log: /' "$LOG"; }
}
name="trello label: each runner label moves the card to its state's list (defaults, one lists call, one card GET)"
for pair in regent-working:lst-doing regent-spec-review:lst-rev regent-review:lst-rev regent-needs-human:lst-block \
            regent-failed:lst-block; do
  trk trello label AaAa1111 -regent-working "+${pair%%:*}"
  expect_code 0; moved "${pair#*:}"
  [ "$(grep -c "CALL GET $TR/boards/brd1/lists?filter=open&fields=id,name&$AUTH" "$LOG")" = 1 ] && ok || bad "lists calls for ${pair%%:*}"
  [ "$(grep -c "CALL GET $TR/cards/AaAa1111?fields=idLabels,idList&$AUTH" "$LOG")" = 1 ] && ok || bad "card GETs for ${pair%%:*}"
done
name="trello label: the last added runner label wins"
trk trello label AaAa1111 +regent-working -regent-needs-human +regent-review
expect_code 0; moved lst-rev
name="trello label: a change with no added runner label → no lists call, no move"
trk trello label AaAa1111 -regent-working
expect_code 0; expect_nolog "/lists"; expect_nolog "CALL PUT"
trk trello label AaAa1111 +size:M
expect_code 0; expect_nolog "/lists"; expect_nolog "CALL PUT"
name="trello label: off → labels only, no lists call"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.working = off"
trk trello label AaAa1111 +regent-working
expect_code 0; expect_nolog "/lists"; expect_nolog "CALL PUT"
expect_log "CALL POST $TR/cards/AaAa1111/idLabels?$AUTH"
name="trello label: the card already in the list → no PUT"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.working = to do"
trk trello label AaAa1111 +regent-working
expect_code 0; expect_log "/lists?filter=open"; expect_nolog "CALL PUT"
name="trello label: a list id; candidate order beats board order"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.parked = Nope, lst-rev ,Blocked"
trk trello label AaAa1111 +regent-failed
expect_code 0; moved lst-rev
name="trello label: no candidate on the board → the WARN, exit 0, labels still changed, no PUT"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.working = Doing,WIP"
trk trello label AaAa1111 +regent-working -regent-needs-human
expect_code 0
expect_err "WARN status.working: none of 'Doing,WIP' is an open list of board brd1 — labels only"
expect_log "CALL POST $TR/cards/AaAa1111/idLabels?$AUTH"
expect_log "CALL DELETE $TR/cards/AaAa1111/idLabels/lab2?$AUTH"
expect_nolog "CALL PUT"
name="trello label: the PUT or the lists GET refused → exit 1 with the ERROR line"
conf "tracker = trello" "tracker.project = brd1" "label = regent"
KEEP_MAP=$MAP; MAP="$T/trello-move.map"; grep -v -e '^PUT' -e '/lists?' "$KEEP_MAP" > "$MAP"
printf 'invalid value for idList' | fixture tr-400
route PUT "$TR/cards/AaAa1111?key=*" 400 tr-400
route GET "$TR/boards/brd1/lists?filter=open&fields=id,name&key=*" 200 tr-board-lists
trk trello label AaAa1111 +regent-working
expect_code 1; expect_err "ERROR 400 invalid value for idList"
grep -v '/lists?' "$KEEP_MAP" > "$MAP"
route GET "$TR/boards/brd1/lists?filter=open&fields=id,name&key=*" 401 tr-400
trk trello label AaAa1111 +regent-working
expect_code 1; expect_err "ERROR 401"; expect_nolog "CALL PUT"
MAP=$KEEP_MAP

name="trello status-check (doctor): one lists call; ok, off, none per state; todo only when set"
W="an open list of board brd1"
conf "tracker = trello" "tracker.project = brd1" "label = regent"
trk trello status-check
expect_code 0
expect_eq "working${TAB}ok${TAB}In Progress${TAB}$W
review${TAB}ok${TAB}Code Review${TAB}$W
parked${TAB}ok${TAB}Blocked${TAB}$W"
[ "$(grep -c '^CALL' "$LOG")" = 1 ] && ok || bad "more than one call"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.todo = Backlog" "status.working = off" \
  "status.review = lst-rev" "status.parked = On Hold, Stuck"
trk trello status-check
expect_code 0
expect_eq "todo${TAB}none${TAB}Backlog${TAB}$W
working${TAB}off${TAB}${TAB}$W
review${TAB}ok${TAB}Code Review${TAB}$W
parked${TAB}none${TAB}On Hold, Stuck${TAB}$W"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.todo = Backlog, to do"
trk trello status-check
expect_code 0
printf '%s\n' "$out" | grep -qxF "todo${TAB}ok${TAB}To Do${TAB}$W" && ok || bad "todo line"
conf "tracker = trello" "tracker.project = brd1" "label = regent"

fixture tr-comment <<'EOF'
{"id":"act1","type":"commentCard","date":"2026-11-17T10:00:00.000Z"}
EOF
route POST "$TR/cards/AaAa1111/actions/comments?key=*" 200 tr-comment
name="trello comment: the file as valid JSON, the created time printed"
trk trello comment AaAa1111 "$T/comment.txt"
expect_code 0
expect_eq "2026-11-17T10:00:00.000Z"
check_posted 0 text

name="trello mr-open: 0 without an API call"
trk trello mr-open AaAa1111
expect_code 0
expect_eq 0
expect_nolog "CALL"
name="trello mr-create / mr-ready: nothing, no API call"
trk trello mr-create regent/aaaa1111-card-a main "Card A" "$T/desc.md" --draft
expect_code 0; expect_eq ""; expect_nolog "CALL"
trk trello mr-ready regent/aaaa1111-card-a
expect_code 0; expect_eq ""; expect_nolog "CALL"

name="trello without REGENT_TRELLO_KEY: exit 2"
KEEP_KEY=$TRELLO_KEY; TRELLO_KEY=""
trk trello list; expect_code 2
expect_err "REGENT_TRELLO_KEY"
TRELLO_KEY=$KEEP_KEY

MAP="$T/trello-401.map"; : > "$MAP"
printf 'invalid token' | fixture tr-401
route GET "$TR/*" 401 tr-401
name="trello 401: exit 1 with the ERROR line"
trk trello list
expect_code 1
expect_err "ERROR 401 invalid token"

# ======================================== create (the morning report's issue) ===========================
GH='https://api.github.com/repos/acme/app'
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice"
fixture gh-issue-new <<'EOF'
{"number":77,"html_url":"https://github.com/acme/app/issues/77"}
EOF
fixture gh-label <<'EOF'
{"name":"x"}
EOF
MAP="$T/gh-create.map"; : > "$MAP"
route POST "$GH/issues" 201 gh-issue-new
route GET "$GH/labels/*" 200 gh-label
name="github create: POST the issue with the title, the file as body, no label; prints the number"
trk github create "Regent autopilot report" "$T/comment.txt" ""
expect_code 0; expect_eq 77
expect_log "CALL POST $GH/issues"
check_posted 0 body
[ "$(jq -c '[.title, .labels]' "$LOG.data.0" 2>/dev/null)" = '["Regent autopilot report",[]]' ] && ok || bad "issue JSON: $(cat "$LOG.data.0")"
name="github create with labels: each label ensured, then the labels in the issue"
trk github create "T" "$T/comment.txt" "a,b"
expect_code 0
expect_log "CALL GET $GH/labels/a"
[ "$(jq -c .labels "$LOG.data.0" 2>/dev/null)" = '["a","b"]' ] && ok || bad "labels: $(cat "$LOG.data.0")"
name="create usage: missing arguments, a tab in the title, a missing file → exit 2, no call"
trk github create "T" "$T/comment.txt"; expect_code 2
trk github create "$(printf 'a\tb')" "$T/comment.txt" ""; expect_code 2
trk github create "T" "$T/none.txt" ""; expect_code 2; expect_nolog "CALL"

GL='https://git.example.com/api/v4/projects/group%2Fapp'
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"
fixture gl-issue-new <<'EOF'
{"iid":31,"id":9031,"web_url":"https://git.example.com/group/app/-/issues/31"}
EOF
MAP="$T/gl-create.map"; : > "$MAP"
route POST "$GL/issues" 201 gl-issue-new
name="gitlab create: POST the issue (description = the file, no labels key without labels); prints the iid"
trk gitlab create "Regent autopilot report" "$T/comment.txt" ""
expect_code 0; expect_eq 31
check_posted 0 description
[ "$(jq -c '[.title, has("labels")]' "$LOG.data.0" 2>/dev/null)" = '["Regent autopilot report",false]' ] && ok || bad "issue JSON: $(cat "$LOG.data.0")"
trk gitlab create "T" "$T/comment.txt" "a,b"
[ "$(jq -r .labels "$LOG.data.0" 2>/dev/null)" = 'a,b' ] && ok || bad "labels: $(cat "$LOG.data.0")"
expect_nolog "/labels"
name="gitlab create with status.todo: its first candidate that is a project label joins the labels (one listing)"
route GET "$GL/labels?include_ancestor_groups=true&*&page=1" 200 gl-labels-1
route GET "$GL/labels?include_ancestor_groups=true&*&page=2" 200 gl-labels-2
route GET "$GL/labels?include_ancestor_groups=true&*&page=3" 200 gl-labels-3
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent" "status.todo = Inbox, to do"
trk gitlab create "T" "$T/comment.txt" "a,b"
expect_code 0; expect_eq 31
[ "$(jq -r .labels "$LOG.data.0" 2>/dev/null)" = 'a,b,To Do' ] && ok || bad "labels: $(cat "$LOG.data.0")"
[ "$(grep -c '^CALL GET' "$LOG")" = 3 ] && ok || bad "not one listing (three pages)"
trk gitlab create "T" "$T/comment.txt" ""
[ "$(jq -r .labels "$LOG.data.0" 2>/dev/null)" = 'To Do' ] && ok || bad "labels: $(cat "$LOG.data.0")"
name="gitlab create with status.todo not a project label: the WARN, created without it, no label created"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent" "status.todo = Backlog"
trk gitlab create "T" "$T/comment.txt" "a"
expect_code 0; expect_eq 31
expect_err "WARN status.todo: none of 'Backlog' is a label of project group/app — created without a status label"
[ "$(jq -r .labels "$LOG.data.0" 2>/dev/null)" = 'a' ] && ok || bad "labels: $(cat "$LOG.data.0")"
[ "$(grep -c '^CALL POST' "$LOG")" = 1 ] && ok || bad "a POST besides the issue"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"

TR='https://api.trello.com/1'
conf "tracker = trello" "tracker.project = brd1" "label = regent"
fixture tr-lists <<'EOF'
[{"id":"list1","name":"Backlog"},{"id":"list2","name":"To do"}]
EOF
fixture tr-card-new <<'EOF'
{"id":"c9","shortLink":"NeWc4rd9"}
EOF
MAP="$T/tr-create.map"; : > "$MAP"
route GET "$TR/boards/brd1/lists?filter=open&fields=id,name&key=*" 200 tr-lists
route POST "$TR/cards?key=*" 200 tr-card-new
name="trello create: a card in the first open list, the file as desc; prints its shortLink"
trk trello create "Regent autopilot report" "$T/comment.txt" ""
expect_code 0; expect_eq NeWc4rd9
check_posted 0 desc
[ "$(jq -c '[.idList, .name]' "$LOG.data.0" 2>/dev/null)" = '["list1","Regent autopilot report"]' ] && ok || bad "card JSON: $(cat "$LOG.data.0")"
expect_nolog "idLabels"
name="trello create with status.todo: the first candidate that is an open list (a name, an id); none → exit 1, no card"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.todo = Inbox, to DO"
trk trello create "T" "$T/comment.txt" ""
expect_code 0
[ "$(jq -r .idList "$LOG.data.0" 2>/dev/null)" = list2 ] && ok || bad "idList: $(cat "$LOG.data.0")"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.todo = list1"
trk trello create "T" "$T/comment.txt" ""
[ "$(jq -r .idList "$LOG.data.0" 2>/dev/null)" = list1 ] && ok || bad "idList: $(cat "$LOG.data.0")"
conf "tracker = trello" "tracker.project = brd1" "label = regent" "status.todo = Done"
trk trello create "T" "$T/comment.txt" ""
expect_code 1; expect_err "status.todo: none of 'Done' is an open list of board brd1"; expect_nolog "CALL POST"

# ======================================== state (blocked-by) ===========================================
GH='https://api.github.com/repos/acme/app'
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice"
fixture gh-issue-open <<'EOF'
{"number":12,"state":"open","title":"x"}
EOF
fixture gh-issue-closed <<'EOF'
{"number":13,"state":"closed","title":"x"}
EOF
fixture gh-gone <<'EOF'
{"message":"This issue was deleted"}
EOF
fixture err500 <<'EOF'
{"message":"boom"}
EOF
MAP="$T/gh-state.map"; : > "$MAP"
route GET "$GH/issues/12" 200 gh-issue-open
route GET "$GH/issues/13" 200 gh-issue-closed
route GET "$GH/issues/14" 410 gh-gone
route GET "$GH/issues/15" 500 err500
name="github state: open, closed; a missing (404) or deleted (410) issue → none; a server error → exit 1"
trk github state 12; expect_code 0; expect_eq open
expect_log "CALL GET $GH/issues/12"
trk github state 13; expect_code 0; expect_eq closed
trk github state 14; expect_code 0; expect_eq none
trk github state 99; expect_code 0; expect_eq none
trk github state 15; expect_code 1
name="state usage: a key outside the tracker's format → exit 2, no call"
trk github state GROUP-12; expect_code 2; expect_nolog "CALL"
trk github state; expect_code 2

GL='https://git.example.com/api/v4/projects/group%2Fapp'
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"
fixture gl-issue-opened <<'EOF'
{"iid":5,"state":"opened"}
EOF
fixture gl-issue-closed <<'EOF'
{"iid":6,"state":"closed"}
EOF
MAP="$T/gl-state.map"; : > "$MAP"
route GET "$GL/issues/5" 200 gl-issue-opened
route GET "$GL/issues/6" 200 gl-issue-closed
name="gitlab state: opened → open, closed; 404 → none"
trk gitlab state 5; expect_code 0; expect_eq open
expect_log "CALL GET $GL/issues/5"
trk gitlab state 6; expect_code 0; expect_eq closed
trk gitlab state 7; expect_code 0; expect_eq none

TR='https://api.trello.com/1'
conf "tracker = trello" "tracker.project = brd1" "label = regent"
fixture tr-card-open <<'EOF'
{"id":"c1","closed":false}
EOF
fixture tr-card-closed <<'EOF'
{"id":"c2","closed":true}
EOF
fixture tr-invalid <<'EOF'
invalid id
EOF
MAP="$T/tr-state.map"; : > "$MAP"
route GET "$TR/cards/AbCd1234?fields=closed&key=*" 200 tr-card-open
route GET "$TR/cards/ArCh1ved?fields=closed&key=*" 200 tr-card-closed
route GET "$TR/cards/BadId000?fields=closed&key=*" 400 tr-invalid
name="trello state: an open card, an archived card → closed; 400 / 404 → none"
trk trello state AbCd1234; expect_code 0; expect_eq open
trk trello state ArCh1ved; expect_code 0; expect_eq closed
trk trello state BadId000; expect_code 0; expect_eq none
trk trello state Gone0000; expect_code 0; expect_eq none

# ======================================== whoami, base-protected ========================================
GH='https://api.github.com/repos/acme/app'
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice"
fixture gh-user <<'EOF'
{"login":"regent-bot","id":7}
EOF
fixture gh-rules-pr <<'EOF'
[{"type":"deletion"},{"type":"pull_request","parameters":{"required_approving_review_count":1}}]
EOF
fixture gh-rules-other <<'EOF'
[{"type":"non_fast_forward"}]
EOF
fixture gh-branch-open <<'EOF'
{"name":"main","protected":false}
EOF
fixture gh-branch-prot <<'EOF'
{"name":"main","protected":true,"protection":{"enabled":true}}
EOF
fixture gh-prot-review <<'EOF'
{"enforce_admins":{"enabled":true},"required_pull_request_reviews":{"required_approving_review_count":1}}
EOF
fixture gh-prot-noadmins <<'EOF'
{"enforce_admins":{"enabled":false},"required_pull_request_reviews":{"required_approving_review_count":1}}
EOF
fixture gh-403 <<'EOF'
{"message":"Resource not accessible by personal access token"}
EOF
# ghp <rules> <branch> [protection]: a map for base-protected: <status>:<fixture> each
ghp() {
  MAP="$T/gh-prot.map"; : > "$MAP"
  route GET "https://api.github.com/user" 200 gh-user
  route GET "$GH/rules/branches/main" "${1%%:*}" "${1#*:}"
  route GET "$GH/branches/main" "${2%%:*}" "${2#*:}"
  [ -n "${3:-}" ] && route GET "$GH/branches/main/protection" "${3%%:*}" "${3#*:}"
  return 0
}
name="github whoami: the token's login"
ghp 200:empty-array 200:gh-branch-open
trk github whoami; expect_code 0; expect_eq "regent-bot"
expect_log "CALL GET https://api.github.com/user"
name="github base-protected: a pull_request rule → yes, no further call"
ghp 200:gh-rules-pr 200:gh-branch-open
trk github base-protected main; expect_code 0; expect_eq yes
expect_nolog "CALL GET $GH/branches/main"
name="github base-protected: no blocking rule, branch not protected → no"
ghp 200:gh-rules-other 200:gh-branch-open
trk github base-protected main; expect_code 0; expect_eq no
name="github base-protected: classic protection with a required review and enforce_admins → yes"
ghp 200:empty-array 200:gh-branch-prot 200:gh-prot-review
trk github base-protected main; expect_code 0; expect_eq yes
name="github base-protected: classic protection readable but admins not included → no (the admin token bypasses)"
ghp 200:empty-array 200:gh-branch-prot 200:gh-prot-noadmins
trk github base-protected main; expect_code 0; expect_eq no
name="github base-protected: protected, the protection 403 → unknown"
ghp 200:empty-array 200:gh-branch-prot 403:gh-403
trk github base-protected main; expect_code 0; expect_eq unknown
name="github base-protected: the rules 403 and the branch unprotected → unknown"
ghp 403:gh-403 200:gh-branch-open
trk github base-protected main; expect_code 0; expect_eq unknown
name="github base-protected: 401 → exit 1"
MAP="$T/gh-401.map"; : > "$MAP"
printf '{"message":"Bad credentials"}' | fixture gh-401
route GET "https://api.github.com/*" 401 gh-401
trk github base-protected main; expect_code 1; expect_err "ERROR 401"
trk github whoami; expect_code 1
name="github base-protected: a bad branch name → exit 2"
trk github base-protected '-x'; expect_code 2
trk github whoami extra; expect_code 2

GL='https://git.example.com/api/v4/projects/group%2Fapp'
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"
fixture gl-user <<'EOF'
{"username":"project_7_bot","id":9}
EOF
fixture gl-branch-locked <<'EOF'
{"name":"main","protected":true,"developers_can_push":false,"can_push":false,"default":true}
EOF
fixture gl-branch-open <<'EOF'
{"name":"main","protected":false,"developers_can_push":false,"can_push":true,"default":true}
EOF
glp() { MAP="$T/gl-prot.map"; : > "$MAP"; route GET "https://git.example.com/api/v4/user" 200 gl-user
        route GET "$GL/repository/branches/main" "${1%%:*}" "${1#*:}"; }
name="gitlab whoami: the token's username"
glp 200:gl-branch-locked
trk gitlab whoami; expect_code 0; expect_eq "project_7_bot"
name="gitlab base-protected: can_push false → yes; true → no; 403 → unknown"
trk gitlab base-protected main; expect_code 0; expect_eq yes
expect_log "CALL GET $GL/repository/branches/main"
glp 200:gl-branch-open
trk gitlab base-protected main; expect_code 0; expect_eq no
glp 403:gh-403
trk gitlab base-protected main; expect_code 0; expect_eq unknown

conf "tracker = trello" "tracker.project = brd1" "label = regent"
fixture tr-me <<'EOF'
{"id":"5f","username":"regentbot"}
EOF
MAP="$T/tr-me.map"; : > "$MAP"
route GET "https://api.trello.com/1/members/me?fields=username&key=*" 200 tr-me
name="trello whoami: the member's username; base-protected unknown without a call"
trk trello whoami; expect_code 0; expect_eq regentbot
trk trello base-protected main; expect_code 0; expect_eq unknown; expect_nolog "CALL"

# ======================================== labeled (E6) =================================================
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice"
MAP="$T/gh-labeled.map"; : > "$MAP"
fixture gh-stop <<'EOF'
[{"number":8,"state":"open","title":"Stop","user":{"login":"alice"},"created_at":"2026-11-10T10:00:00Z",
  "labels":[{"name":"regent-stop"}]},
 {"number":9,"state":"open","title":"A PR","user":{"login":"bob"},"created_at":"2026-11-10T10:00:00Z",
  "labels":[{"name":"regent-stop"}],"pull_request":{"url":"x"}},
 {"number":10,"state":"open","title":"Other","user":{"login":"bob"},"created_at":"2026-11-10T10:00:00Z",
  "labels":[{"name":"bug"}]}]
EOF
route GET "$GH/issues?state=open&labels=regent-stop&*&page=1" 200 gh-stop
route GET "$GH/issues?state=open&labels=regent-stop&*&page=2" 200 empty-array
name="github labeled: key and author of the open issues with the label, pull requests left out"
trk github labeled regent-stop
expect_code 0; expect_eq "8${TAB}alice"
expect_log "CALL GET $GH/issues?state=open&labels=regent-stop&sort=created&direction=asc&per_page=2&page=1"
name="labeled: a label name with a comma or none → exit 2 without a call"
trk github labeled "a,b"; expect_code 2; expect_nolog "CALL"
trk github labeled; expect_code 2
MAP="$T/gh-labeled-err.map"; : > "$MAP"
route GET "$GH/*" 500 gh-401
name="github labeled: an API error → exit 1"
trk github labeled regent-stop; expect_code 1

conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"
MAP="$T/gl-labeled.map"; : > "$MAP"
fixture gl-stop <<'EOF'
[{"iid":11,"state":"opened","title":"Stop","author":{"username":"bob"},"created_at":"2026-11-10T10:00:00.000Z",
  "labels":["regent-stop","x"]}]
EOF
route GET "$GL/issues?state=opened&labels=regent-stop&*&page=1" 200 gl-stop
name="gitlab labeled: key and author"
trk gitlab labeled regent-stop
expect_code 0; expect_eq "11${TAB}bob"

conf "tracker = trello" "tracker.project = brd1" "label = regent"
MAP="$T/tr-labeled.map"; : > "$MAP"
fixture tr-stop <<EOF
[{"id":"$A","shortLink":"AaAa1111","name":"Card A","closed":false,"labels":[{"name":"regent-stop"}],
  "actions":[{"type":"createCard","memberCreator":{"username":"alice"}}]},
 {"id":"$B","shortLink":"BbBb2222","name":"Card B","closed":false,"labels":[{"name":"regent"}],"actions":[]}]
EOF
route GET "$TR/boards/brd1/cards?fields=*&limit=2&key=*" 200 tr-stop
route GET "$TR/boards/brd1/cards?fields=*&limit=2&before=*&key=*" 200 empty-array
name="trello labeled: the cards with the label, author from createCard"
trk trello labeled regent-stop
expect_code 0; expect_eq "AaAa1111${TAB}alice"
# ======================================== review and CI feedback (E9) ===================================
ESC=$(printf '\033')
# a job log of 252 lines: the last 200 are kept, the colour codes and CRs removed
{ printf 'start\n'; i=1; while [ "$i" -le 250 ]; do printf 'line %s\r\n' "$i"; i=$((i + 1)); done
  printf '%s[31mERROR%s[0m tests failed\n' "$ESC" "$ESC"; } | fixture job-log
check_log_tail() {  # <job> <lines "line n" expected>
  local sec
  sec=$(printf '%s\n' "$out" | awk -v h="--- $1 ---" '$0 == h { on = 1; next } on && /^--- / { exit } on')
  [ "$(printf '%s\n' "$sec" | grep -c '^line [0-9]*$')" = "$2" ] && ok || bad "$1: not the last 200 lines (CRs?)"
  printf '%s\n' "$sec" | grep -qx 'ERROR tests failed' && ok || bad "$1: the colour codes not removed"
  printf '%s\n' "$sec" | grep -q '^line 51$' && bad "$1: a line before the last 200" || ok
}

conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice,bob"
GH='https://api.github.com/repos/acme/app'
MAP="$T/gh-review.map"; : > "$MAP"
fixture gh-prs-all <<'EOF'
[{"number":12,"state":"closed","merged_at":"2026-11-01T10:00:00Z","head":{"ref":"regent/1-x","sha":"old"},"html_url":"https://github.com/acme/app/pull/12"},
 {"number":30,"state":"open","merged_at":null,"head":{"ref":"regent/1-x","sha":"abc"},"html_url":"https://github.com/acme/app/pull/30"}]
EOF
fixture gh-pr-30 <<'EOF'
{"number":30,"state":"open","mergeable":true,"head":{"ref":"regent/1-x","sha":"abc"},"html_url":"https://github.com/acme/app/pull/30"}
EOF
fixture gh-prs-open-x <<'EOF'
[{"number":30,"state":"open","draft":false,"head":{"ref":"regent/1-x","sha":"abc"},"html_url":"https://github.com/acme/app/pull/30"}]
EOF
fixture gh-runs-abc <<'EOF'
{"total_count":3,"check_runs":[
 {"id":500,"name":"build","status":"completed","conclusion":"success","app":{"slug":"github-actions"},"output":{}},
 {"id":501,"name":"test","status":"completed","conclusion":"failure","app":{"slug":"github-actions"},"output":{}},
 {"id":502,"name":"lint","status":"completed","conclusion":"timed_out","app":{"slug":"other-ci"},
  "output":{"title":"Lint timed out","summary":"eslint ran 10 min","text":null}}]}
EOF
fixture gh-status-abc <<'EOF'
{"state":"failure","total_count":2,"statuses":[{"context":"ci/ext","state":"error","description":"boom","target_url":"https://ci.example/1"},
 {"context":"ci/ok","state":"success"}]}
EOF
fixture gh-prs-all-y <<'EOF'
[{"number":31,"state":"open","merged_at":null,"head":{"ref":"regent/1-y","sha":"yyy"},"html_url":"https://github.com/acme/app/pull/31"}]
EOF
fixture gh-pr-31 <<'EOF'
{"number":31,"state":"open","mergeable":null}
EOF
fixture gh-runs-yyy <<'EOF'
{"total_count":2,"check_runs":[{"id":1,"name":"a","status":"completed","conclusion":"success"},{"id":2,"name":"b","status":"in_progress","conclusion":null}]}
EOF
fixture gh-status-none <<'EOF'
{"state":"pending","total_count":0,"statuses":[]}
EOF
fixture gh-prs-all-z <<'EOF'
[{"number":40,"state":"closed","merged_at":"2026-11-02T10:00:00Z","head":{"ref":"regent/1-z","sha":"zzz"},"html_url":"https://github.com/acme/app/pull/40"}]
EOF
fixture gh-runs-none <<'EOF'
{"total_count":0,"check_runs":[]}
EOF
fixture gh-threads <<'EOF'
{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[
 {"isResolved":false,"path":"web/a.js","line":5,"originalLine":5,"comments":{"nodes":[
   {"databaseId":9001,"author":{"login":"alice"},"createdAt":"2026-11-12T10:00:00Z","path":"web/a.js","line":5,"originalLine":5,"body":"Use \"const\"\nhere\tplease"},
   {"databaseId":9002,"author":{"login":"bob"},"createdAt":"2026-11-12T11:00:00Z","path":"web/a.js","line":null,"originalLine":4,"body":"Still open"}]}},
 {"isResolved":true,"path":"web/b.js","line":1,"originalLine":1,"comments":{"nodes":[
   {"databaseId":9003,"author":{"login":"alice"},"createdAt":"2026-11-12T12:00:00Z","path":"web/b.js","line":1,"body":"resolved"}]}},
 {"isResolved":false,"path":"web/c.js","line":2,"originalLine":2,"comments":{"nodes":[
   {"databaseId":9004,"author":{"login":"alice"},"createdAt":"2026-11-10T09:00:00Z","path":"web/c.js","line":2,"body":"before since"}]}},
 {"isResolved":false,"path":null,"line":null,"originalLine":null,"comments":{"nodes":[
   {"databaseId":9005,"author":null,"createdAt":"2026-11-12T13:00:00Z","path":null,"line":null,"body":"no file"}]}}]}}}}}
EOF
fixture gh-comment-9002 <<'EOF'
{"id":9002,"in_reply_to_id":9001,"body":"Still open"}
EOF
fixture gh-reply <<'EOF'
{"id":9100,"created_at":"2026-11-17T11:00:00Z"}
EOF
route GET "$GH/pulls?state=all&head=acme%3Aregent%2F1-x&per_page=100" 200 gh-prs-all
route GET "$GH/pulls?state=all&head=acme%3Aregent%2F1-y&per_page=100" 200 gh-prs-all-y
route GET "$GH/pulls?state=all&head=acme%3Aregent%2F1-z&per_page=100" 200 gh-prs-all-z
route GET "$GH/pulls?state=all&head=acme%3Aregent%2F1-n&per_page=100" 200 empty-array
route GET "$GH/pulls?state=open&head=acme%3Aregent%2F1-x&per_page=100" 200 gh-prs-open-x
route GET "$GH/pulls?state=open&head=acme%3Aregent%2F1-n&per_page=100" 200 empty-array
route GET "$GH/pulls/30" 200 gh-pr-30
route GET "$GH/pulls/31" 200 gh-pr-31
route GET "$GH/commits/abc/check-runs?per_page=100" 200 gh-runs-abc
route GET "$GH/commits/abc/status" 200 gh-status-abc
route GET "$GH/commits/yyy/check-runs?per_page=100" 200 gh-runs-yyy
route GET "$GH/commits/yyy/status" 200 gh-status-none
route GET "$GH/commits/zzz/check-runs?per_page=100" 200 gh-runs-none
route GET "$GH/commits/zzz/status" 200 gh-status-none
route POST "https://api.github.com/graphql" 200 gh-threads
route GET "$GH/pulls/comments/9002" 200 gh-comment-9002
route POST "$GH/pulls/30/comments/9001/replies" 201 gh-reply
route GET "$GH/actions/jobs/501/logs" 200 job-log

name="github mr-status: the newest PR of the branch; a failed check run → failed; mergeable from the single PR"
trk github mr-status regent/1-x
expect_code 0
expect_eq "open${TAB}failed${TAB}yes${TAB}https://github.com/acme/app/pull/30"
expect_log "CALL GET $GH/commits/abc/check-runs?per_page=100"
expect_nolog "commits/old"
name="github mr-status: a run in progress → running; mergeable null → unknown; no commit status is no CI"
trk github mr-status regent/1-y
expect_code 0
expect_eq "open${TAB}running${TAB}unknown${TAB}https://github.com/acme/app/pull/31"
name="github mr-status: a merged PR without checks → merged none unknown; no PR → none none unknown -"
trk github mr-status regent/1-z
expect_code 0
expect_eq "merged${TAB}none${TAB}unknown${TAB}https://github.com/acme/app/pull/40"
expect_nolog "CALL GET $GH/pulls/40"
trk github mr-status regent/1-n
expect_code 0
expect_eq "none${TAB}none${TAB}unknown${TAB}-"

name="github mr-comments: unresolved threads only (GraphQL), newer than <since>, path:line, the body on one line"
trk github mr-comments regent/1-x 2026-11-11T00:00:00Z
expect_code 0
expect_eq "9001${TAB}alice${TAB}2026-11-12T10:00:00Z${TAB}web/a.js:5${TAB}Use \"const\"\\nhere\\tplease
9002${TAB}bob${TAB}2026-11-12T11:00:00Z${TAB}web/a.js:4${TAB}Still open
9005${TAB}ghost${TAB}2026-11-12T13:00:00Z${TAB}-${TAB}no file"
expect_log "CALL POST https://api.github.com/graphql"
[ "$(jq -c .variables "$LOG.data.0" 2>/dev/null)" = '{"o":"acme","r":"app","n":30}' ] && ok || bad "graphql variables: $(cat "$LOG.data.0")"
jq -r .query "$LOG.data.0" 2>/dev/null | grep -q 'reviewThreads.*isResolved' && ok || bad "graphql query"
name="github mr-comments: no open PR → nothing, no GraphQL call"
trk github mr-comments regent/1-n 2026-11-11T00:00:00Z
expect_code 0; expect_eq ""; expect_nolog "graphql"

name="github mr-reply: a reply to a reply goes to the thread's first comment; the file as valid JSON"
trk github mr-reply regent/1-x 9002 "$T/comment.txt"
expect_code 0
expect_eq "2026-11-17T11:00:00Z"
expect_log "CALL POST $GH/pulls/30/comments/9001/replies"
check_posted 0 body
name="github mr-reply: no open PR → exit 1"
trk github mr-reply regent/1-n 9002 "$T/comment.txt"
expect_code 1; expect_err "ERROR 404 no open pull request"

name="github ci-log: the failing jobs' names, then each job's log tail (Actions through the redirect, an app's output, a status)"
trk github ci-log regent/1-x
expect_code 0
[ "$(printf '%s\n' "$out" | sed -n '1,3p')" = "test
lint
ci/ext" ] && ok || bad "the names first"
check_log_tail test 199
expect_log "CALL GET $GH/actions/jobs/501/logs"
awk -v c="CALL GET $GH/actions/jobs/501/logs" '$0 == c { on = 1; next } on && /^ARGV/ { print; exit }' "$LOG" | grep -q ' -L' \
  && ok || bad "the log call does not follow the redirect"
printf '%s\n' "$out" | grep -qx 'Lint timed out' && ok || bad "the app run's output"
printf '%s\n' "$out" | grep -qx 'boom https://ci.example/1' && ok || bad "the status's description and link"
printf '%s\n' "$out" | grep -q 'build' && bad "a successful job listed" || ok

name="review verbs: usage errors exit 2 without a call"
trk github mr-status feature/x; expect_code 2; expect_nolog "CALL"
trk github mr-comments regent/1-x yesterday; expect_code 2
trk github mr-reply regent/1-x 'a b' "$T/comment.txt"; expect_code 2
trk github mr-reply regent/1-x 9002 "$T/missing.txt"; expect_code 2
trk github ci-log; expect_code 2

fixture gh-reviews-1 <<'EOF'
[{"id":801,"user":{"login":"alice"},"state":"CHANGES_REQUESTED","body":"Please split this\nfunction","submitted_at":"2026-11-12T10:00:00Z"},
 {"id":802,"user":{"login":"bob"},"state":"COMMENTED","body":"Looks odd","submitted_at":"2026-11-12T11:00:00Z"}]
EOF
fixture gh-reviews-2 <<'EOF'
[{"id":803,"user":{"login":"alice"},"state":"APPROVED","body":"LGTM","submitted_at":"2026-11-12T12:00:00Z"},
 {"id":804,"user":{"login":"alice"},"state":"COMMENTED","body":"  \n","submitted_at":"2026-11-12T12:30:00Z"}]
EOF
fixture gh-reviews-3 <<'EOF'
[{"id":805,"user":{"login":"alice"},"state":"CHANGES_REQUESTED","body":"before since","submitted_at":"2026-11-10T00:00:00Z"}]
EOF
fixture gh-talk-1 <<'EOF'
[{"id":701,"user":{"login":"alice"},"created_at":"2026-11-12T09:00:00Z","body":"Also update the README"},
 {"id":702,"user":{"login":"alice"},"created_at":"2026-11-12T09:30:00Z","body":"  /regent status"}]
EOF
fixture gh-talk-2 <<'EOF'
[{"id":703,"user":{"login":"bot"},"created_at":"2026-11-12T09:40:00Z","body":"Regent autopilot: delivered on hostA"},
 {"id":704,"user":{"login":"alice"},"created_at":"2026-11-10T08:00:00Z","body":"before since"}]
EOF
fixture gh-talk-3 <<'EOF'
[{"id":705,"user":{"login":"alice"},"created_at":"2026-11-12T13:30:00Z","body":"> Use\n\nFixed in abc1234 (T-03: x).\n\nRegent autopilot, rework round 1 — resolving the thread is yours.\n"}]
EOF
fixture gh-review-801 <<'EOF'
{"id":801,"user":{"login":"alice"},"state":"CHANGES_REQUESTED","body":"\nPlease split this\nfunction"}
EOF
fixture gh-talk-701 <<'EOF'
{"id":701,"user":{"login":"alice"},"body":"Also update the README"}
EOF
route GET "$GH/pulls/30/reviews?per_page=2&page=1" 200 gh-reviews-1
route GET "$GH/pulls/30/reviews?per_page=2&page=2" 200 gh-reviews-2
route GET "$GH/pulls/30/reviews?per_page=2&page=3" 200 gh-reviews-3
route GET "$GH/issues/30/comments?since=*&page=1" 200 gh-talk-1
route GET "$GH/issues/30/comments?since=*&page=2" 200 gh-talk-2
route GET "$GH/issues/30/comments?since=*&page=3" 200 gh-talk-3
route GET "$GH/pulls/30/reviews/801" 200 gh-review-801
route GET "$GH/issues/comments/701" 200 gh-talk-701
route POST "$GH/issues/30/comments" 201 gh-reply

name="github mr-comments, rework.comments = threads (default): no review or conversation call"
trk github mr-comments regent/1-x 2026-11-11T00:00:00Z
expect_code 0
expect_nolog "/reviews"
expect_nolog "/issues/30/comments"
name="github mr-comments, rework.comments = all: the threads, then the review summaries, then the conversation"
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice,bob" "rework.comments = all"
trk github mr-comments regent/1-x 2026-11-11T00:00:00Z
expect_code 0
expect_eq "9001${TAB}alice${TAB}2026-11-12T10:00:00Z${TAB}web/a.js:5${TAB}Use \"const\"\\nhere\\tplease
9002${TAB}bob${TAB}2026-11-12T11:00:00Z${TAB}web/a.js:4${TAB}Still open
9005${TAB}ghost${TAB}2026-11-12T13:00:00Z${TAB}-${TAB}no file
review-801${TAB}alice${TAB}2026-11-12T10:00:00Z${TAB}-${TAB}Please split this\\nfunction
review-802${TAB}bob${TAB}2026-11-12T11:00:00Z${TAB}-${TAB}Looks odd
comment-701${TAB}alice${TAB}2026-11-12T09:00:00Z${TAB}-${TAB}Also update the README"
expect_log "CALL GET $GH/pulls/30/reviews?per_page=2&page=3"
expect_log "CALL GET $GH/issues/30/comments?since=2026-11-11T00%3A00%3A00Z&per_page=2&page=1"
name="github mr-reply on a review-* id: a PR conversation comment, the original's first line quoted"
trk github mr-reply regent/1-x review-801 "$T/comment.txt"
expect_code 0
expect_eq "2026-11-17T11:00:00Z"
expect_log "CALL GET $GH/pulls/30/reviews/801"
expect_log "CALL POST $GH/issues/30/comments"
expect_nolog "/replies"
{ printf '> Please split this\n\n'; cat "$T/comment.txt"; } > "$T/quoted.txt"
if jq -j .body "$LOG.data.0" > "$T/posted" 2>/dev/null && cmp -s "$T/posted" "$T/quoted.txt"; then ok
else bad "posted body: $(cat "$LOG.data.0" 2>/dev/null)"; fi
name="github mr-reply on a comment-* id: the conversation comment read for the quote"
trk github mr-reply regent/1-x comment-701 "$T/comment.txt"
expect_code 0
expect_log "CALL GET $GH/issues/comments/701"
jq -r .body "$LOG.data.0" 2>/dev/null | head -n 1 | grep -qx '> Also update the README' && ok || bad "quote: $(cat "$LOG.data.0")"
name="github mr-reply: a review-/comment- id without a number → exit 2, no call"
trk github mr-reply regent/1-x review-abc "$T/comment.txt"; expect_code 2; expect_nolog "CALL"
conf "tracker = github" "tracker.project = acme/app" "label = regent" "allowed_authors = alice,bob"


conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"
GL='https://git.example.com/api/v4/projects/group%2Fapp'
MAP="$T/gl-review.map"; : > "$MAP"
fixture gl-mrs-all <<'EOF'
[{"iid":3,"source_branch":"regent/5-x","state":"merged"},{"iid":8,"source_branch":"regent/5-x","state":"opened"}]
EOF
fixture gl-mrs-open <<'EOF'
[{"iid":8,"source_branch":"regent/5-x","state":"opened","web_url":"https://git.example.com/group/app/-/merge_requests/8"}]
EOF
fixture gl-mr-8 <<'EOF'
{"iid":8,"state":"opened","head_pipeline":{"id":77,"status":"failed"},"has_conflicts":false,"merge_status":"can_be_merged",
 "web_url":"https://git.example.com/group/app/-/merge_requests/8"}
EOF
fixture gl-disc-1 <<'EOF'
[{"id":"d1abc","notes":[
   {"id":101,"system":false,"resolvable":true,"resolved":false,"author":{"username":"alice"},"created_at":"2026-11-12T10:00:00.000Z",
    "position":{"new_path":"app/x.rb","new_line":7,"old_path":"app/x.rb","old_line":6},"body":"Rename \"x\"\nplease"},
   {"id":102,"system":true,"resolvable":false,"author":{"username":"alice"},"created_at":"2026-11-12T10:01:00.000Z","body":"changed the line"}]},
 {"id":"d2abc","notes":[{"id":103,"system":false,"resolvable":true,"resolved":true,"author":{"username":"bob"},"created_at":"2026-11-12T11:00:00.000Z","body":"done"}]}]
EOF
fixture gl-disc-2 <<'EOF'
[{"id":"d3abc","notes":[{"id":104,"system":false,"resolvable":false,"author":{"username":"bob"},"created_at":"2026-11-12T12:00:00.000Z","body":"plain comment"}]},
 {"id":"d4abc","notes":[{"id":105,"system":false,"resolvable":true,"resolved":false,"author":{"username":"bob"},"created_at":"2026-11-09T12:00:00.000Z","position":null,"body":"old"}]}]
EOF
fixture gl-note <<'EOF'
{"id":110,"created_at":"2026-11-17T12:00:00.000Z"}
EOF
fixture gl-jobs-failed <<'EOF'
[{"id":601,"name":"rspec","status":"failed","stage":"test"}]
EOF
{ sed 1d "$FX/job-log"; printf 'section_end:1700000001:step_script\r%s[0K\n' "$ESC"; } | fixture gl-trace
route GET "$GL/merge_requests?state=all&source_branch=regent%2F5-x&order_by=created_at&sort=desc&per_page=100" 200 gl-mrs-all
route GET "$GL/merge_requests?state=all&source_branch=regent%2F5-n&order_by=created_at&sort=desc&per_page=100" 200 empty-array
route GET "$GL/merge_requests?state=opened&source_branch=regent%2F5-x&per_page=100" 200 gl-mrs-open
route GET "$GL/merge_requests/8" 200 gl-mr-8
route GET "$GL/merge_requests/8/discussions?per_page=2&page=1" 200 gl-disc-1
route GET "$GL/merge_requests/8/discussions?per_page=2&page=2" 200 gl-disc-2
route GET "$GL/merge_requests/8/discussions?per_page=2&page=3" 200 empty-array
route POST "$GL/merge_requests/8/discussions/d1abc/notes" 201 gl-note
route GET "$GL/pipelines/77/jobs?scope%5B%5D=failed&per_page=2&page=1" 200 gl-jobs-failed
route GET "$GL/jobs/601/trace" 200 gl-trace

name="gitlab mr-status: the newest MR, head_pipeline failed, can_be_merged → open failed yes"
trk gitlab mr-status regent/5-x
expect_code 0
expect_eq "open${TAB}failed${TAB}yes${TAB}https://git.example.com/group/app/-/merge_requests/8"
expect_log "CALL GET $GL/merge_requests/8"
trk gitlab mr-status regent/5-n
expect_code 0; expect_eq "none${TAB}none${TAB}unknown${TAB}-"
name="gitlab mr-comments: resolvable unresolved notes newer than <since> — no system, resolved or plain note"
trk gitlab mr-comments regent/5-x 2026-11-11T00:00:00Z
expect_code 0
expect_eq "101${TAB}alice${TAB}2026-11-12T10:00:00.000Z${TAB}app/x.rb:7${TAB}Rename \"x\"\\nplease"
expect_log "CALL GET $GL/merge_requests/8/discussions?per_page=2&page=2"
name="gitlab mr-reply: a note in the discussion that holds the comment"
trk gitlab mr-reply regent/5-x 101 "$T/comment.txt"
expect_code 0
expect_eq "2026-11-17T12:00:00.000Z"
expect_log "CALL POST $GL/merge_requests/8/discussions/d1abc/notes"
check_posted 0 body
name="gitlab mr-reply: a note of no discussion → exit 1"
trk gitlab mr-reply regent/5-x 999 "$T/comment.txt"
expect_code 1; expect_err "ERROR 404 no discussion"
name="gitlab ci-log: the failed jobs of the head pipeline, each trace's tail without the section markers"
trk gitlab ci-log regent/5-x
expect_code 0
[ "$(printf '%s\n' "$out" | head -n 1)" = rspec ] && ok || bad "the name first"
check_log_tail rspec 198
printf '%s\n' "$out" | grep -q 'section_start' && bad "a section marker left" || ok

conf "tracker = trello" "tracker.project = brd1" "label = regent"
MAP="$T/tr-review.map"; : > "$MAP"
name="trello review verbs: mr-status none none unknown -, the others nothing — no API call"
trk trello mr-status regent/1-x; expect_code 0; expect_eq "none${TAB}none${TAB}unknown${TAB}-"
trk trello mr-comments regent/1-x 2026-11-11T00:00:00Z; expect_code 0; expect_eq ""
trk trello mr-reply regent/1-x 1 "$T/comment.txt"; expect_code 0; expect_eq ""
trk trello ci-log regent/1-x; expect_code 0; expect_eq ""
expect_nolog "CALL"

# ======================================== archive after merge (E10) =====================================
MAP="$T/gh-merged.map"; : > "$MAP"
conf "tracker = github" "tracker.project = acme/app" "label = regent"
fixture gh-closed-1 <<'EOF'
[{"number":9,"merged_at":"2026-11-15T10:00:00Z","head":{"ref":"regent/7-add-ping"}},
 {"number":8,"merged_at":null,"head":{"ref":"regent/6-closed-unmerged"}}]
EOF
fixture gh-closed-2 <<'EOF'
[{"number":5,"merged_at":"2026-11-16T09:00:00Z","head":{"ref":"feature/foreign"}},
 {"number":4,"merged_at":"2026-11-16T08:00:00Z","head":{"ref":"regent/3-newer"}}]
EOF
route GET "$GH/pulls?state=closed&sort=updated&direction=desc&per_page=2&page=1" 200 gh-closed-1
route GET "$GH/pulls?state=closed&sort=updated&direction=desc&per_page=2&page=2" 200 gh-closed-2
route GET "$GH/pulls?state=closed&sort=updated&direction=desc&per_page=2&page=3" 200 empty-array
name="github mr-merged: merged PRs of the prefix only (not a closed unmerged one, not a foreign branch), newest merge first, every page"
trk github mr-merged
expect_code 0
expect_eq "regent/3-newer${TAB}2026-11-16T08:00:00Z
regent/7-add-ping${TAB}2026-11-15T10:00:00Z"
expect_log "CALL GET $GH/pulls?state=closed&sort=updated&direction=desc&per_page=2&page=3"
name="github mr-merged: stops at REGENT_TRACKER_MAX pull requests looked at"
MAXV=2 trk github mr-merged
expect_code 0
expect_nolog "&page=2"
expect_eq "regent/7-add-ping${TAB}2026-11-15T10:00:00Z"
name="github mr-merged: an argument is a usage error, an API error exit 1"
trk github mr-merged regent/x; expect_code 2; expect_nolog "CALL"
MAP="$T/gh-merged-err.map"; : > "$MAP"
route GET "$GH/pulls?state=closed*" 500 empty-array
trk github mr-merged; expect_code 1; expect_err "ERROR 500"

MAP="$T/gl-merged.map"; : > "$MAP"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"
fixture gl-merged-1 <<'EOF'
[{"iid":12,"source_branch":"regent/9-x","merged_at":"2026-11-16T07:00:00.000Z","updated_at":"2026-11-16T07:00:01.000Z"},
 {"iid":11,"source_branch":"hotfix/y","merged_at":"2026-11-16T08:00:00.000Z"}]
EOF
fixture gl-merged-2 <<'EOF'
[{"iid":10,"source_branch":"regent/9-x","merged_at":"2026-11-10T07:00:00.000Z"}]
EOF
route GET "$GL/merge_requests?state=merged&order_by=updated_at&sort=desc&per_page=2&page=1" 200 gl-merged-1
route GET "$GL/merge_requests?state=merged&order_by=updated_at&sort=desc&per_page=2&page=2" 200 gl-merged-2
name="gitlab mr-merged: state=merged, the prefix only, one line per branch (its newest merge)"
trk gitlab mr-merged
expect_code 0
expect_eq "regent/9-x${TAB}2026-11-16T07:00:00.000Z"
expect_log "CALL GET $GL/merge_requests?state=merged&order_by=updated_at&sort=desc&per_page=2&page=2"

conf "tracker = trello" "tracker.project = brd1" "label = regent"
MAP="$T/tr-merged.map"; : > "$MAP"
name="trello mr-merged: nothing, no API call (no archive after merge on Trello)"
trk trello mr-merged; expect_code 0; expect_eq ""
expect_nolog "CALL"

# ======================================== mr-body (E16) ================================================
MAP="$T/gh-body.map"; : > "$MAP"
conf "tracker = github" "tracker.project = acme/app" "label = regent"
fixture gh-prs-body <<'EOF'
[{"number":12,"state":"closed","merged_at":null,"head":{"ref":"regent/7-add-ping"},"body":"the older PR"},
 {"number":15,"state":"closed","merged_at":"2026-11-17T10:00:00Z","head":{"ref":"regent/7-add-ping"},"body":"Line one\r\nLog: sha256 `abc` over 1 bytes"},
 {"number":20,"state":"open","head":{"ref":"regent/7-add-ping-archive"},"body":"another branch"}]
EOF
fixture gh-prs-nobody <<'EOF'
[{"number":16,"state":"open","head":{"ref":"regent/8-x"},"body":null}]
EOF
route GET "$GH/pulls?state=all&head=acme%3Aregent%2F7-add-ping&per_page=100" 200 gh-prs-body
route GET "$GH/pulls?state=all&head=acme%3Aregent%2F8-x&per_page=100" 200 gh-prs-nobody
route GET "$GH/pulls?state=all&head=acme%3Aregent%2F9-none&per_page=100" 200 empty-array
name="github mr-body: state=all, the newest of the branch's PRs (a merged one), its body as it is"
trk github mr-body regent/7-add-ping
expect_code 0
expect_eq "$(printf 'Line one\r\nLog: sha256 `abc` over 1 bytes')"
expect_log "CALL GET $GH/pulls?state=all&head=acme%3Aregent%2F7-add-ping&per_page=100"
name="github mr-body: no PR, or a PR without a body → nothing, exit 0"
trk github mr-body regent/9-none; expect_code 0; expect_eq ""
trk github mr-body regent/8-x; expect_code 0; expect_eq ""
name="mr-body usage: a branch outside branch_prefix or no branch → exit 2, no call"
trk github mr-body feature/x; expect_code 2; expect_nolog "CALL"
trk github mr-body; expect_code 2; expect_nolog "CALL"

MAP="$T/gl-body.map"; : > "$MAP"
conf "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = group/app" "label = regent"
fixture gl-mrs-body <<'EOF'
[{"iid":4,"source_branch":"regent/5-x","state":"closed","description":"old"},
 {"iid":9,"source_branch":"regent/5-x","state":"merged","description":"the description"}]
EOF
route GET "$GL/merge_requests?state=all&source_branch=regent%2F5-x&order_by=created_at&sort=desc&per_page=100" 200 gl-mrs-body
route GET "$GL/merge_requests?state=all&source_branch=regent%2F5-n&order_by=created_at&sort=desc&per_page=100" 200 empty-array
name="gitlab mr-body: the newest merge request's description (merged); no MR → nothing"
trk gitlab mr-body regent/5-x; expect_code 0; expect_eq "the description"
trk gitlab mr-body regent/5-n; expect_code 0; expect_eq ""

MAP="$T/tr-body.map"; : > "$MAP"
conf "tracker = trello" "tracker.project = brd1" "label = regent"
name="trello mr-body: nothing, no API call"
trk trello mr-body regent/1-x; expect_code 0; expect_eq ""
expect_nolog "CALL"

# ======================================== secrets ======================================================
name="the token and the Trello key never appear in stdout or stderr"
if grep -qF -e "$TOKEN" -e "$TRELLO_KEY" "$ALL"; then bad "a secret in the output"; else ok; fi
name="the token and the Trello key never appear on curl's command line"
if grep '^ARGV' "$T/all.log" | grep -qF -e "$TOKEN" -e "$TRELLO_KEY"; then bad "a secret in curl's argv"; else ok; fi

# ======================================== status (tracker-lib, shared) ===================================
# lib <script>: run <script> with tracker-lib.sh sourced in the project (no adapter, no call)
lib() { out=$(cd "$P" && "$BASH" -c '. "$1/tracker-lib.sh"; eval "$2"' _ "$TRK" "$1" 2>&1); code=$?; }
OPTS='[{"id":"l1","names":["To Do"],"label":"To Do"},{"id":"l2","names":["In Progress"],"label":"In Progress"},{"id":"l3","names":["Blocked","Stuck"],"label":"Blocked"},{"id":"-","names":["Code Review"],"label":"Code Review"}]'
name="status_state: working / review / parked from the added runner labels; the last one wins; none without one"
lib 'for s in "+regent-working" "+regent-spec-review" "+regent-review" "+regent-needs-human" "+regent-failed" \
       "-regent-working +regent-approved" "+size:M" "+regent-working -regent-needs-human +regent-failed" \
       "+regent-review +regent-working"; do printf "[%s]" "$(status_state $s)"; done'
expect_eq "[working][review][review][parked][parked][][][parked][working]"
name="status_value: the key's value; off and empty print nothing"
lib 'CFG_STATUS_WORKING="Doing,In Progress"; CFG_STATUS_REVIEW=off; CFG_STATUS_PARKED=""; CFG_STATUS_TODO=Inbox
     for k in working review parked todo; do printf "[%s]" "$(status_value $k)"; done'
expect_eq "[Doing,In Progress][][][Inbox]"
name="status_pick: candidate order beats the tracker's; an id; a name case-insensitive and trimmed; an alias name; none"
lib "o='$OPTS'"'; for v in "Blocked, in progress" " l2 ,To Do" "  in PROGRESS  " "stuck" "Nope,Doing" ",,To Do" "code review"; do
       printf "[%s]" "$(status_pick "$o" "$v" | tr "\t" "|")"; done'
expect_eq "[l3|Blocked][l2|In Progress][l2|In Progress][l3|Blocked][][l1|To Do][-|Code Review]"
name="status_move: no state or off → no options call; no match → the WARN, 0; a match → apply; - → no apply"
lib "o='$OPTS'"'; tracker_status_options() { echo OPTIONS >&2; printf "%s" "$o"; }
     tracker_status_where() { printf "a list of board %s" "$1"; }
     tracker_status_apply() { echo "APPLY $1 $2" >&2; }
     CFG_STATUS_WORKING="Doing,In Progress"; CFG_STATUS_REVIEW="Code Review"; CFG_STATUS_PARKED=off
     status_move K1 +size:M; status_move K2 +regent-failed; status_move K3 +regent-working
     status_move K4 +regent-review; CFG_STATUS_WORKING=Nope; status_move K5 +regent-working; echo "rc=$?"
     tracker_status_options() { return 1; }; ( status_move K6 +regent-working ); echo "rc6=$?"'
expect_eq "OPTIONS
APPLY K3 l2
OPTIONS
OPTIONS
WARN status.working: none of 'Nope' is a list of board K5 — labels only
rc=0
rc6=1"
name="status_report: ok, off, none per state, todo when set (use or ignored), what it was checked against"
lib "o='$OPTS'"'; CFG_STATUS_WORKING="Doing,In Progress"; CFG_STATUS_REVIEW=off; CFG_STATUS_PARKED="On Hold"; CFG_STATUS_TODO=""
     status_report "$o" use X; CFG_STATUS_TODO="to do"; status_report "$o" use Y | head -n 1; status_report "$o" ignored Z | head -n 1'
expect_eq "working${TAB}ok${TAB}In Progress${TAB}X
review${TAB}off${TAB}${TAB}X
parked${TAB}none${TAB}On Hold${TAB}X
todo${TAB}ok${TAB}To Do${TAB}Y
todo${TAB}ignored${TAB}to do${TAB}Z"
name="status: tracker-lib's label names equal select.sh's L_* constants"
for pair in WORKING:WORKING SPEC:SPEC REVIEW:REVIEW NEEDS:NEEDS FAILED:FAILED; do
  a=$(sed -n "s/^TRK_L_${pair%%:*}=\([^ ;]*\).*/\1/p" "$TRK/tracker-lib.sh")
  b=$(tr ';' '\n' < "$TRK/select.sh" | sed -n "s/^ *L_${pair#*:}=\([^ ]*\).*/\1/p" | head -n 1)
  [ -n "$a" ] && [ "$a" = "$b" ] && ok || bad "TRK_L_${pair%%:*}='$a' differs from select.sh L_${pair#*:}='$b'"
done

echo "autopilot-trackers.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
