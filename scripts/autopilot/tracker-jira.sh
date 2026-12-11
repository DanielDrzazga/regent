#!/usr/bin/env bash
# tracker-jira.sh — the autopilot tracker adapter for Jira issues: Jira Cloud (REST v3, https://<tracker.host>/rest/api/3)
# or Jira Data Center / Server (REST v2, https://<tracker.host>/rest/api/2), picked by jira.api = cloud | dc.
#
# One interface for all trackers (docs/autopilot.md → Tracker adapters). Reads ai/autopilot.conf of the current
# directory: tracker.host (the site: acme.atlassian.net, or jira.example.com[:port][/context]), tracker.project (the
# project key, PROJ), label (the opt-in label), jira.api, jira.issue_type, status.working / .review / .parked (status.todo
# is ignored: a new issue starts in its workflow's initial status).
# A key is the issue key (PROJ-123, any project); the author is the issue's creator (never its reporter, which a
# user with Modify Reporter can set to anyone) — its accountId on cloud, its name on dc; the runner's labels are Jira
# labels, one to one (Jira creates a label the first time an issue gets it). Every time printed is UTC
# YYYY-MM-DDTHH:MM:SSZ. Bodies: cloud writes the text as ADF (a block between blank lines a paragraph, a newline a
# hardBreak, a ``` fence a codeBlock; text nodes without marks) and reads ADF back to text (adf_text); dc sends and
# reads the string as it is. A body over 32 000 characters is cut there, with a last line saying so.
# Every endpoint below is written from the Jira REST API reference, not from a live call — to verify live.
#
# Usage (in the project root):  bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot/tracker-jira.sh <verb> [args]
#   list                    open issues with the label, every page:
#                           key <TAB> author <TAB> labels(comma) <TAB> created(ISO) <TAB> title <TAB> updated(ISO)
#                           <TAB> native: the issue type's and the priority's names (issuetype.name, priority.name;
#                           either may be absent) — the JQL `project = "PROJ" AND labels = "<label>" AND
#                           statusCategory != Done ORDER BY created ASC, key ASC`; cloud: GET /search/jql?jql=…&fields=
#                           summary,labels,creator,created,updated,issuetype,priority&maxResults={page size}
#                           [&nextPageToken=…] until isLast or no nextPageToken; dc: GET
#                           /search?jql=…&fields=…&startAt={n}&maxResults={page size} until startAt + the page ≥ total
#                           or a short page
#   labeled <label>         the same search with <label>, fields=creator: key <TAB> author
#   show <key>              GET /issue/{key}?fields=summary,description,issuelinks: the summary, blank line, the
#                           description as text, then — when the issue has inward Blocks links (type.name Blocks with
#                           an inwardIssue) — a line `Blocked by: <keys>`
#   state <key>             GET /issue/{key}?fields=status → status.statusCategory.key: done → closed, new and
#                           indeterminate → open; 404 → none
#   comments <key> <since>  GET /issue/{key}/comment?orderBy=created&startAt={n}&maxResults={page size}, every page:
#                           author <TAB> created <TAB> body (one line, \n escaped) of the comments created after <since>
#   label <key> +a -b …     PUT /issue/{key} {update: {labels: [{add: "a"}, {remove: "b"}]}} (one call; removing an
#                           absent label is a no-op); a label with a space → exit 2. Then tracker-lib's status_move:
#                           when an added runner label calls for a state whose status.<state> is not off, GET
#                           /issue/{key}?fields=status&expand=transitions — the candidates match the issue's current
#                           status (no call: it is there) and the transitions offered from it, by id, name or target
#                           status name (case-insensitive) — and POST /issue/{key}/transitions {transition: {id}}; none
#                           → the WARN, exit 0 (the label is the runner's state; the status only shows it to people)
#   comment <key> <file>    POST /issue/{key}/comment {body}; prints its created time
#   mr-open <key>           0 — no merge requests in Jira (no API call)
#   mr-create <branch> <base> <title> <file> [--draft], mr-ready <branch>
#                           nothing (no API call): the runner names the pushed branch in a comment
#   create <title> <file> <labels>
#                           POST /issue {fields: {project: {key}, issuetype: {name: jira.issue_type}, summary,
#                           description (none for an empty file), labels}}; prints the new issue's key
#   whoami                  GET /myself → accountId (cloud), name (dc)
#   base-protected <branch> unknown (no API call): the git host's protection is not Jira's
#   mr-status <branch>      `none none unknown -` (no API call); mr-comments, mr-reply, ci-log, mr-merged, mr-body:
#                           nothing (no API call — no rework, sync or archive after merge on Jira, no MR description)
#   issue-types             GET /issue/createmeta/{project}/issuetypes → the issue type names, one per line (doctor)
#   status-check            GET /project/{project}/statuses → tracker-lib's status_report against the statuses of the
#                           project's workflows, by id or name (doctor; status.todo: ignored)
# Rate limits: every call goes through tracker-lib's api with TRK_RETRY=1 — a 429 is called again after Retry-After
#   seconds (absent: 5), at most 3 calls; a Retry-After above 30 → exit 1 at once (the next tick tries again).
# Environment: REGENT_TRACKER_TOKEN — cloud: an Atlassian API token, sent as `Authorization: Basic
#   base64(REGENT_JIRA_EMAIL:token)`; dc: a personal access token (Jira 8.14 or later), sent as `Authorization: Bearer`;
#   REGENT_JIRA_EMAIL — cloud only, the Atlassian account that owns the token; both reach curl only on its stdin;
#   REGENT_TRACKER_PAGE_SIZE, REGENT_TRACKER_MAX — paging (scripts/autopilot/tracker-lib.sh).
# Exit codes: 0 ok · 1 API error (`ERROR <status> <text>` on stderr) · 2 usage, config or a missing token or email.

set -u
umask 077
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/tracker-lib.sh"

# a body is cut at JIRA_CUT characters (Jira's field limit is 32 767 — to verify live)
JIRA_CUT=32000

tracker_url() { printf 'https://%s%s%s' "$CFG_TRACKER_HOST" "$JIRA_BASE" "$1"; }
tracker_headers() {
  if [ "$CFG_JIRA_API" = cloud ]; then printf '%s\n' "Authorization: Basic $JIRA_BASIC"
  else printf '%s\n' "Authorization: Bearer $REGENT_TRACKER_TOKEN"; fi
  printf '%s\n' "Accept: application/json" "User-Agent: regent-autopilot"
}
tracker_key_ok() { jira_key_ok "$1"; }

# _host_ok <host>: host[:port] (letters, digits, . -) and path segments of letters, digits, . _ -
_host_ok() {
  local hp=${1%%/*} path seg al="${JIRA_UP}abcdefghijklmnopqrstuvwxyz0123456789"
  path=${1#"$hp"}
  case "$hp" in ''|[.:-]*|*[!${al}.:-]*|*:*:*|*:) return 1 ;; esac
  case "$hp" in *:*) case "${hp#*:}" in *[!0123456789]*) return 1 ;; esac ;; esac
  [ -z "$path" ] && return 0
  path=${path#/}
  [ -n "$path" ] || return 1
  local IFS=/
  for seg in $path; do
    case "$seg" in ''|.|..|*[!${al}._-]*) return 1 ;; esac
  done
  case "$path" in */) return 1 ;; esac
  return 0
}

tracker_check_config() {
  _host_ok "$CFG_TRACKER_HOST" \
    || die_usage "tracker.host '$CFG_TRACKER_HOST' is not a Jira site (acme.atlassian.net, or jira.example.com[:port][/context])"
  case "$CFG_TRACKER_PROJECT" in
    [$JIRA_UP]?*) case "$CFG_TRACKER_PROJECT" in *[!${JIRA_UP}0123456789_]*) die_usage "tracker.project '$CFG_TRACKER_PROJECT' is not a Jira project key (PROJ)" ;; esac ;;
    *) die_usage "tracker.project '$CFG_TRACKER_PROJECT' is not a Jira project key (PROJ)" ;;
  esac
  if [ "$CFG_JIRA_API" = cloud ]; then
    [ -n "${REGENT_JIRA_EMAIL:-}" ] || die_usage "REGENT_JIRA_EMAIL not set (env file or environment) — jira.api = cloud needs the account of the API token"
    JIRA_BASE=/rest/api/3
    # base64 of email:token through a pipe (printf is a builtin): neither is on a command line
    JIRA_BASIC=$(printf '%s:%s' "$REGENT_JIRA_EMAIL" "$REGENT_TRACKER_TOKEN" | jq -Rrs '@base64')
    TRK_MASK=$JIRA_BASIC
  else
    JIRA_BASE=/rest/api/2
  fi
  TRK_RETRY=1
}

JIRA_DEFS=$(cat <<'EOF'
def utc: if . == null or . == "" then "" else epoch | todate end;
def who($api): if $api == "cloud" then .accountId // "" else .name // "" end;
def cut: if length > 32000 then .[0:32000] + "\n… (cut: Jira's 32 767-character field limit)" else . end;
def nl_trim: sub("\n+\\z"; "");
def text_node: if . == "" then empty else {type: "text", text: .} end;
def adf_para: {type: "paragraph", content: [range(0; length) as $i | (if $i > 0 then {type: "hardBreak"} else empty end),
  (.[$i] | text_node)]};
def adf_code: {type: "codeBlock"} + (if .lang != "" then {attrs: {language: .lang}} else {} end)
  + {content: [.lines | join("\n") | text_node]};
def adf_flush: if (.p | length) > 0 then .b += [.p | adf_para] | .p = [] else . end;
# text → ADF: blocks between blank lines are paragraphs, a newline in one a hardBreak, a ``` fence a codeBlock
def adf_doc:
  gsub("\r"; "") | sub("\n\\z"; "") | split("\n")
  | reduce .[] as $l ({b: [], p: [], c: null};
      if .c != null then
        if ($l | startswith("```")) then .b += [.c | adf_code] | .c = null else .c.lines += [$l] end
      elif ($l | startswith("```")) then adf_flush | .c = {lang: ($l[3:] | sub("^\\s+"; "") | sub("\\s+\\z"; "")), lines: []}
      elif $l == "" then adf_flush
      else .p += [$l] end)
  | adf_flush | (if .c != null then .b += [.c | adf_code] else . end)
  | {type: "doc", version: 1, content: (if (.b | length) > 0 then .b else [{type: "paragraph", content: []}] end)};
# ADF → text
def adf_node:
  def inner: [.content[]? | adf_node] | join("");
  def item: inner | nl_trim | gsub("\n\n+"; "\n") | gsub("\n"; "\n  ");
  .type as $t
  | if $t == "text" then .text // ""
    elif $t == "hardBreak" then "\n"
    elif $t == "mention" then .attrs.text // ""
    elif $t == "emoji" then .attrs.text // .attrs.shortName // ""
    elif $t == "inlineCard" then .attrs.url // ""
    elif $t == "blockCard" then (.attrs.url // "") + "\n\n"
    elif $t == "paragraph" then inner + "\n\n"
    elif $t == "heading" then ("#" * (.attrs.level // 1)) + " " + inner + "\n\n"
    elif $t == "bulletList" then ([.content[]? | "- " + item] | join("\n")) + "\n\n"
    elif $t == "orderedList" then (.attrs.order // 1) as $o
      | ([.content // [] | range(0; length) as $i | "\($o + $i). " + (.[$i] | item)] | join("\n")) + "\n\n"
    elif $t == "codeBlock" then (inner) as $c
      | "```" + (.attrs.language // "") + "\n" + (if $c == "" then "" else $c + "\n" end) + "```\n\n"
    elif $t == "blockquote" then (inner | nl_trim | split("\n") | map("> " + .) | join("\n")) + "\n\n"
    elif $t == "rule" then "---\n\n"
    elif $t == "table" then ([.content[]? | [.content[]? | inner | nl_trim | gsub("\n+"; " ")] | join(" | ")] | join("\n")) + "\n\n"
    else inner end;
def adf_text: adf_node | nl_trim;
# a body to the API and back: cloud ADF, dc the string as it is; both cut at 32 000 characters
def body_out($api): cut | if $api == "cloud" then adf_doc else . end;
def body_in: if type == "object" then adf_text elif type == "string" then . else "" end;
EOF
)
JQ_ALL="$JQ_DEFS$JIRA_DEFS"

# _jql <label>: the search of the open issues of the project carrying <label>, URL-encoded
_jql() {
  jq -rn --arg p "$CFG_TRACKER_PROJECT" --arg l "$1" '
    def q: "\"" + (gsub("\\\\"; "\\\\") | gsub("\""; "\\\"")) + "\"";
    "project = \($p | q) AND labels = \($l | q) AND statusCategory != Done ORDER BY created ASC, key ASC" | @uri'
}

# _page_n <json> <field>: the length of the page's array <field>; not a Jira page → ERROR, return 1
_page_n() {
  printf '%s' "$1" | jq --arg f "$2" 'if type == "object" and (.[$f] | type) == "array" then .[$f] | length else error("x") end' 2>/dev/null \
    || { echo "ERROR 200 not a Jira page of $2: $(printf '%s' "$1" | head -c 200 | tr '\t\r\n' '   ')" >&2; return 1; }
}

# _start_pages <path?query> <field>: GET page after page by startAt (dc search, comments on both), the arrays <field>
# concatenated; stops at startAt + the page ≥ total, a short page (shorter than the maxResults the answer names) or
# REGENT_TRACKER_MAX items (a WARN)
_start_pages() {
  local path=$1 field=$2 start=0 out n total max acc
  acc=$(mktemp "$TRK_TMP/pages.XXXXXX") || return 1
  printf '[]' > "$acc"
  while :; do
    out=$(api GET "$path&startAt=$start&maxResults=$PAGE_SIZE") || return 1
    n=$(_page_n "$out" "$field") || return 1
    printf '%s' "$out" | jq --arg f "$field" '.[$f]' | jq -s '.[0] + .[1]' "$acc" - > "$acc.tmp" && mv "$acc.tmp" "$acc"
    set -- "$path" "$field" $(printf '%s' "$out" | jq -r '"\(.total // -1 | floor) \(.maxResults // -1 | floor)"')
    total=$3; max=$4; [ "$max" -gt 0 ] || max=$PAGE_SIZE
    start=$((start + n))
    [ "$n" -lt "$max" ] || [ "$n" -eq 0 ] && break
    [ "$total" -ge 0 ] && [ "$start" -ge "$total" ] && break
    if [ "$start" -ge "$TRK_MAX" ]; then
      echo "WARN more than $TRK_MAX items at ${path%%\?*} — stopped at $TRK_MAX" >&2
      break
    fi
  done
  cat "$acc"
}

# _search <label> <fields>: the open issues carrying <label>, every page — one JSON array of Jira issues
_search() {
  local jql acc out n total=0 token=""
  jql=$(_jql "$1")
  if [ "$CFG_JIRA_API" = dc ]; then
    _start_pages "/search?jql=$jql&fields=$2" issues
    return
  fi
  acc=$(mktemp "$TRK_TMP/search.XXXXXX") || return 1
  printf '[]' > "$acc"
  while :; do
    out=$(api GET "/search/jql?jql=$jql&fields=$2&maxResults=$PAGE_SIZE${token:+&nextPageToken=$(uri "$token")}") || return 1
    n=$(_page_n "$out" issues) || return 1
    printf '%s' "$out" | jq '.issues' | jq -s '.[0] + .[1]' "$acc" - > "$acc.tmp" && mv "$acc.tmp" "$acc"
    total=$((total + n))
    token=$(printf '%s' "$out" | jq -r 'if .isLast == true then "" else .nextPageToken // "" end')
    [ -n "$token" ] || break
    if [ "$total" -ge "$TRK_MAX" ]; then
      echo "WARN more than $TRK_MAX items at /search/jql — stopped at $TRK_MAX" >&2
      break
    fi
  done
  cat "$acc"
}

verb_list() {
  local items
  items=$(_search "$CFG_LABEL" summary,labels,creator,created,updated,issuetype,priority) || exit 1
  printf '%s' "$items" | jq -r --arg api "$CFG_JIRA_API" "$JQ_ALL"'
    .[] | [.key, (.fields.creator // {} | who($api)), (.fields.labels // [] | join(",")), (.fields.created | utc),
           (.fields.summary // "" | oneline), (.fields.updated // .fields.created | utc),
           ([.fields.issuetype.name?, .fields.priority.name?] | native)]
    | join("\t")'
}

verb_labeled() {
  local items
  items=$(_search "$1" creator) || exit 1
  printf '%s' "$items" | jq -r --arg api "$CFG_JIRA_API" "$JQ_ALL"'.[] | [.key, (.fields.creator // {} | who($api))] | join("\t")'
}

verb_show() {
  local issue
  issue=$(api GET "/issue/$1?fields=summary,description,issuelinks") || exit 1
  printf '%s' "$issue" | jq -r "$JQ_ALL"'
    (.fields.description | body_in) as $d
    | ([.fields.issuelinks[]? | select(.type.name == "Blocks" and .inwardIssue != null) | .inwardIssue.key]
       | reduce .[] as $k ([]; if index([$k]) then . else . + [$k] end)) as $b
    | (.fields.summary // ""), "",
      (if ($b | length) > 0 then (if $d == "" then "" else $d + "\n\n" end) + "Blocked by: " + ($b | join(", ")) else $d end)'
}

verb_state() {
  local issue rc
  issue=$(API_ALLOW=404 api GET "/issue/$1?fields=status"); rc=$?
  case "$rc" in
    0) printf '%s' "$issue" | jq -r 'if .fields.status.statusCategory.key == "done" then "closed" else "open" end' ;;
    4) echo none ;;
    *) exit 1 ;;
  esac
}

verb_comments() {
  local items
  items=$(_start_pages "/issue/$1/comment?orderBy=created" comments) || exit 1
  printf '%s' "$items" | jq -r --arg since "$2" --arg api "$CFG_JIRA_API" "$JQ_ALL"'
    ($since | epoch) as $s | .[] | select((.created | epoch) > $s)
    | [(.author // {} | who($api)), (.created | utc), (.body | body_in | esc)] | join("\t")'
}

# the status hooks of tracker-lib's status_move: the issue's status ("-": no call) and the transitions offered from it
tracker_status_options() {
  local out
  out=$(api GET "/issue/$1?fields=status&expand=transitions") || return 1
  printf '%s' "$out" | jq -c '
    [(.fields.status // empty | {id: "-", names: [.name, (.id // "" | tostring)], label: .name}),
     (.transitions[]? | {id: (.id | tostring), names: [.name, .to.name], label: (.to.name // .name)})]'
}
tracker_status_where() { printf 'the status of %s or a transition offered from it' "$1"; }
tracker_status_apply() {
  local json
  json=$(mktemp "$TRK_TMP/transition.XXXXXX")
  jq -n --arg id "$2" '{transition: {id: $id}}' > "$json"
  api POST "/issue/$1/transitions" "$json" >/dev/null
}

verb_label() {
  local key=$1 a json
  shift
  for a in "$@"; do
    case "$a" in *[[:space:]]*) die_usage "'${a#?}': a Jira label has no space" ;; esac
  done
  json=$(mktemp "$TRK_TMP/label.XXXXXX")
  printf '%s\n' "$@" | jq -R . | jq -s '{update: {labels: [.[] | if startswith("+") then {add: .[1:]} else {remove: .[1:]} end]}}' \
    > "$json" || exit 1
  api PUT "/issue/$key" "$json" >/dev/null || exit 1
  status_move "$key" "$@"
}

verb_comment() {
  local json out
  json=$(mktemp "$TRK_TMP/comment.XXXXXX")
  jq -Rs --arg api "$CFG_JIRA_API" "$JQ_ALL"'{body: body_out($api)}' "$2" > "$json" || exit 1
  out=$(api POST "/issue/$1/comment" "$json") || exit 1
  printf '%s' "$out" | jq -r "$JQ_ALL"'.created | utc'
}

verb_mr_open() { echo 0; }
# no merge requests in Jira: the runner pushes the branch and names it in a comment
verb_mr_create() { :; }
verb_mr_ready() { :; }

verb_create() {
  local json out key
  case "$3" in *[[:space:]]*) die_usage "'$3': a Jira label has no space" ;; esac
  json=$(mktemp "$TRK_TMP/issue.XXXXXX")
  jq -Rs --arg api "$CFG_JIRA_API" --arg p "$CFG_TRACKER_PROJECT" --arg type "$CFG_JIRA_ISSUE_TYPE" --arg t "$1" \
    --arg l "$3" "$JQ_ALL"'
    {fields: ({project: {key: $p}, issuetype: {name: $type}, summary: $t,
               labels: [$l | split(",")[] | select(. != "")]}
              + (if . == "" then {} else {description: body_out($api)} end))}' "$2" > "$json" || exit 1
  out=$(api POST /issue "$json") || exit 1
  key=$(printf '%s' "$out" | jq -r '.key // ""')
  [ -n "$key" ] || { echo "ERROR 200 the created issue has no key" >&2; exit 1; }
  printf '%s\n' "$key"
}

verb_whoami() {
  local me
  me=$(api GET /myself) || exit 1
  printf '%s' "$me" | jq -r --arg api "$CFG_JIRA_API" "$JQ_ALL"'if type == "object" then who($api) | select(. != "") else empty end'
}

verb_issue_types() {
  local out
  out=$(api GET "/issue/createmeta/$CFG_TRACKER_PROJECT/issuetypes") || exit 1
  printf '%s' "$out" | jq -r '(.issueTypes // .values // [])[] | .name // empty'
}

# the doctor's check of the status keys against the statuses of the project's workflows (one call; the move itself
# needs a transition to that status from the issue's own); status.todo is ignored on Jira
verb_status_check() {
  local out
  out=$(api GET "/project/$CFG_TRACKER_PROJECT/statuses") || exit 1
  status_report "$(printf '%s' "$out" | jq -c '[.[]?.statuses[]? | {id: (.id | tostring), names: [.name], label: .name}]
    | unique_by(.id)')" ignored "a status of project $CFG_TRACKER_PROJECT"
}

# the git host is not Jira: its branch protection cannot be read here (no API call)
verb_base_protected() { echo unknown; }
# nor its merge requests, review comments and pipelines (no API call): no rework candidates on Jira
verb_mr_status() { printf 'none\tnone\tunknown\t-\n'; }
verb_mr_comments() { :; }
verb_mr_reply() { :; }
verb_ci_log() { :; }
verb_mr_merged() { :; }
verb_mr_body() { :; }

tracker_main "$@"
