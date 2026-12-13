#!/usr/bin/env bash
# tracker-github.sh — the autopilot tracker adapter for GitHub issues (REST v3, api.github.com).
#
# One interface for all trackers (docs/autopilot.md → Tracker adapters). Reads ai/autopilot.conf of the current
# directory: tracker.project = owner/repo, label (the opt-in label), branch_prefix, github.project and
# github.status_field (the Projects (v2) single-select field the status.todo / .working / .review / .parked options
# are taken from; github.project empty → the status keys are not used, no GraphQL call). A key is the issue number.
#
# Usage (in the project root):  bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot/tracker-github.sh <verb> [args]
#   list                    open issues with the label (pull requests left out), every page:
#                           key <TAB> author <TAB> labels(comma) <TAB> created(ISO) <TAB> title <TAB> updated(ISO)
#                           <TAB> native: the issue type's name (`type.name` — an organization's issue types; absent
#                           or null: empty; to verify live)
#   labeled <label>         open issues carrying <label> (pull requests left out): key <TAB> author
#   show <key>              title, blank line, body
#   state <key>             open | closed of the issue (GET /repos/{r}/issues/{n}); none when it does not exist (404,
#                           410 deleted)
#   comments <key> <since>  author <TAB> created <TAB> body (one line, \n escaped) of the comments newer than <since>
#   label <key> +a -b …     add / remove labels; a missing label is created in the repo first. Then, with
#                           github.project set, tracker-lib's status_move: when an added runner label calls for a state
#                           whose status.<state> is not off, one GraphQL query (the project's id, the field's id and
#                           options, the issue's node id and its item in the project with the field's current option);
#                           the issue not in the project → addProjectV2ItemById; then updateProjectV2ItemFieldValue —
#                           no mutation when the item has that option already. No option matches, no such field, or the
#                           project not readable (null in the answer) → the WARN, exit 0 (labels only); another GraphQL
#                           error (the issue missing) or a mutation's → exit 1
#   comment <key> <file>    post the file as a comment; prints its created time
#   mr-open <key>           the number of open pull requests whose head branch starts with branch_prefix — not an
#                           archive PR (head ending in -archive and title starting `docs: archive `: outside wip)
#   mr-create <branch> <base> <title> <description-file> [--draft]
#                           POST a pull request (draft with --draft), or PATCH the title, body and base of the open
#                           one of <branch>; prints number <TAB> html_url
#   mr-ready <branch>       mark the open draft pull request of <branch> ready (GraphQL
#                           markPullRequestReadyForReview); prints number <TAB> html_url, nothing when none
#   create <title> <file> <labels>
#                           POST /repos/{r}/issues (title, the file as body, the labels — each created first when
#                           missing); prints the new issue number. status.todo and github.project set: then the
#                           project query, addProjectV2ItemById and updateProjectV2ItemFieldValue with the first
#                           candidate that is an option; none, or any failure there → `WARN status.todo: …` on stderr,
#                           exit 0 (the issue stays created)
#   whoami                  GET /user → login
#   base-protected <branch> yes | no | unknown: GET /repos/{r}/rules/branches/{b} (a pull_request or update rule →
#                           yes), then GET /repos/{r}/branches/{b} (protected false → no) and, when protected,
#                           GET …/branches/{b}/protection (admin only: without enforce_admins → no; a required
#                           review, push restrictions or a lock → yes); a 403/404 the answer depends on → unknown
#   mr-status <branch>      the newest pull request of <branch> (state=all): state <TAB> ci <TAB> mergeable <TAB> html_url;
#                           ci from the head's check runs and commit statuses (GET …/commits/{sha}/check-runs, /status)
#   mr-comments <branch> <since>
#                           the unresolved review threads of the open pull request (GraphQL reviewThreads — REST has
#                           no resolved state): id <TAB> author <TAB> created <TAB> path:line <TAB> body, newer than <since>
#                           — with rework.comments = all also the review summaries (GET /repos/{r}/pulls/{n}/reviews:
#                           CHANGES_REQUESTED or COMMENTED, a non-empty body, submitted_at > since → id review-<id>) and the
#                           PR conversation (GET /repos/{r}/issues/{n}/comments: created_at > since, not /regent…, not
#                           Regent autopilot…, not the runner's own rework reply → id comment-<id>), path -; both endpoints
#                           written from the API reference — to verify live
#   mr-reply <branch> <id> <file>
#                           POST /repos/{r}/pulls/{n}/comments/{thread's first comment}/replies; prints its created time
#                           — a review-<id> or comment-<id> (no thread on GitHub): GET …/pulls/{n}/reviews/{id} or
#                           …/issues/comments/{id}, then POST /repos/{r}/issues/{n}/comments `> <its first line, 200
#                           characters>`, a blank line, the file (to verify live)
#   mr-body <branch>        the description (body) of the newest pull request of <branch> in any state, merged ones
#                           too (GET /repos/{r}/pulls?state=all&head={owner}:{branch} → the highest number's .body);
#                           nothing when none — `autopilot.sh audit verify` reads it (to verify live)
#   mr-merged               the merged pull requests whose head branch starts with branch_prefix: branch <TAB>
#                           merged_at, newest merge first, at most 50 (GET /repos/{r}/pulls?state=closed&sort=updated
#                           &direction=desc, page by page — a closed, unmerged PR has merged_at null)
#   ci-log <branch>         the failing check runs and statuses of the open pull request's head: names, then per job
#                           `--- <name> ---` and the last 200 lines of its log (GitHub Actions: GET
#                           /repos/{r}/actions/jobs/{id}/logs; another app: the run's output text)
#   status-check            doctor: github.project empty → nothing; else the project query (no issue), then
#                           tracker-lib's status_report against the field's options; the project not readable or no
#                           single-select field of that name → exit 1 with the ERROR line
# The GraphQL shapes (Projects v2) were written from the API reference, not from a live call — to verify live.
# Environment: REGENT_TRACKER_TOKEN — a token with issues and pull requests access (Authorization: Bearer); with
#   github.project also Projects: a classic token's `project` scope, a fine-grained token's Projects read and write on
#   the project's owner;
#   REGENT_TRACKER_PAGE_SIZE, REGENT_TRACKER_MAX — paging (scripts/autopilot/tracker-lib.sh).
# Exit codes: 0 ok · 1 API error (`ERROR <status> <text>` on stderr) · 2 usage, config or a missing token.

set -u
umask 077
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/tracker-lib.sh"

GITHUB_API=https://api.github.com

tracker_url() { printf '%s%s' "$GITHUB_API" "$1"; }
tracker_headers() {
  printf '%s\n' "Authorization: Bearer $REGENT_TRACKER_TOKEN" "Accept: application/vnd.github+json" \
    "X-GitHub-Api-Version: 2022-11-28" "User-Agent: regent-autopilot"
}
tracker_key_ok() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
tracker_check_config() {
  case "$CFG_TRACKER_PROJECT" in
    */*/*|/*|*/|*[!A-Za-z0-9._/-]*) die_usage "tracker.project '$CFG_TRACKER_PROJECT' is not owner/repo" ;;
    */*) REPO="/repos/$CFG_TRACKER_PROJECT" ;;
    *) die_usage "tracker.project '$CFG_TRACKER_PROJECT' is not owner/repo" ;;
  esac
  _gh_project
}

# _gh_project: github.project → GH_PROJ (orgs/<org>/<n> or users/<user>/<n>; empty: the status keys are not used),
# GH_PROJ_ROOT (the GraphQL root field: organization, user), GH_PROJ_OWNER, GH_PROJ_NUMBER — the URL form
# (https://github.com/orgs/<org>/projects/<n>[/views/<v>][/]) reduced to the short one (config.sh validated the form)
_gh_project() {
  local p=${CFG_GITHUB_PROJECT:-}
  GH_PROJ=""; GH_PROJ_ROOT=""; GH_PROJ_OWNER=""; GH_PROJ_NUMBER=""
  [ -n "$p" ] || return 0
  p=${p#https://github.com/}; p=${p%/}
  case "$p" in */views/*) p=${p%/views/*} ;; esac
  case "$p" in */projects/*) p="${p%%/projects/*}/${p##*/projects/}" ;; esac
  case "$p" in
    orgs/?*/?*) GH_PROJ_ROOT=organization ;;
    users/?*/?*) GH_PROJ_ROOT=user ;;
  esac
  GH_PROJ_OWNER=${p#*/}; GH_PROJ_OWNER=${GH_PROJ_OWNER%/*}; GH_PROJ_NUMBER=${p##*/}
  case "$GH_PROJ_OWNER" in ''|*/*) GH_PROJ_ROOT="" ;; esac
  case "$GH_PROJ_NUMBER" in ''|0*|*[!0123456789]*) GH_PROJ_ROOT="" ;; esac
  [ -n "$GH_PROJ_ROOT" ] \
    || die_usage "github.project '$CFG_GITHUB_PROJECT' is not orgs/<org>/<number>, users/<user>/<number> or the project's URL"
  GH_PROJ=$p
}

# _issues <label>: the open issues carrying <label>, every page, pull requests left out (one JSON array)
_issues() {
  local items
  items=$(api_pages "$REPO/issues?state=open&labels=$(uri "$1")&sort=created&direction=asc") || return 1
  printf '%s' "$items" | jq --arg label "$1" '[.[] | select(has("pull_request") | not) | select(.state == "open")
    | select([.labels[].name] | index($label))]'
}

verb_list() {
  local items
  items=$(_issues "$CFG_LABEL") || exit 1
  printf '%s' "$items" | jq -r "$JQ_DEFS"'
    .[] | [(.number | tostring), .user.login, ([.labels[].name] | join(",")), .created_at, (.title | oneline),
           (.updated_at // .created_at), ([if (.type | type) == "object" then .type.name else null end] | native)]
    | join("\t")'
}

verb_labeled() {
  local items
  items=$(_issues "$1") || exit 1
  printf '%s' "$items" | jq -r '.[] | [(.number | tostring), .user.login] | join("\t")'
}

verb_show() {
  local issue
  issue=$(api GET "$REPO/issues/$1") || exit 1
  printf '%s' "$issue" | jq -r '.title, "", (.body // "")'
}

verb_state() {
  local issue rc
  issue=$(API_ALLOW="404 410" api GET "$REPO/issues/$1"); rc=$?
  case "$rc" in
    0) printf '%s' "$issue" | jq -r 'if .state == "closed" then "closed" else "open" end' ;;
    4) echo none ;;
    *) exit 1 ;;
  esac
}

verb_comments() {
  local items
  items=$(api_pages "$REPO/issues/$1/comments?since=$(uri "$2")") || exit 1
  printf '%s' "$items" | jq -r --arg since "$2" "$JQ_DEFS"'
    ($since | epoch) as $s | .[] | select((.created_at | epoch) > $s)
    | [.user.login, .created_at, ((.body // "") | esc)] | join("\t")'
}

# ensure_label <name>: create it in the repo when GET says 404
ensure_label() {
  local rc json
  API_ALLOW=404 api GET "$REPO/labels/$(uri "$1")" >/dev/null; rc=$?
  case "$rc" in
    0) return 0 ;;
    4) json=$(mktemp "$TRK_TMP/label.XXXXXX")
       jq -n --arg n "$1" '{name: $n, color: "6f42c1", description: "Regent autopilot"}' > "$json"
       api POST "$REPO/labels" "$json" >/dev/null ;;
    *) return 1 ;;
  esac
}

verb_label() {
  local key=$1 a add="" json rc
  shift
  for a in "$@"; do
    case "$a" in +*) ensure_label "${a#+}" || exit 1; add="$add${add:+,}${a#+}" ;; esac
  done
  if [ -n "$add" ]; then
    json=$(mktemp "$TRK_TMP/add.XXXXXX")
    jq -n --arg l "$add" '{labels: ($l | split(","))}' > "$json"
    api POST "$REPO/issues/$key/labels" "$json" >/dev/null || exit 1
  fi
  for a in "$@"; do
    case "$a" in
      -*) API_ALLOW=404 api DELETE "$REPO/issues/$key/labels/$(uri "${a#-}")" >/dev/null; rc=$?
          [ "$rc" -eq 0 ] || [ "$rc" -eq 4 ] || exit 1 ;;
    esac
  done
  [ -z "$GH_PROJ" ] || status_move "$key" "$@"
}

# --- the task status: the single-select field of a GitHub project (docs/autopilot.md#task-status) -------------------
# The calls: one query (project + field + options, and with an issue its node id and its item in the project), at most
# two mutations (addProjectV2ItemById when the issue is not in the project, updateProjectV2ItemFieldValue).

# _gql_msg <answer>: the first GraphQL error message, masked, one line, at most 200 characters
_gql_msg() {
  local m
  m=$(printf '%s' "$1" | jq -r '(.errors // [])[0].message // "no data in the answer"' 2>/dev/null) || m="not a JSON answer"
  mask "$(printf '%s' "$m" | head -c 200 | tr '\t\r\n' '   ')"
}

# _gql_mutate <json file> <jq path>: one mutation; a 200 with errors or without <path> → `ERROR 200 <message>`, return 1
_gql_mutate() {
  local out
  out=$(api POST /graphql "$1") || return 1
  if ! printf '%s' "$out" | jq -e "((.errors // []) | length) == 0 and ($2 != null)" >/dev/null 2>&1; then
    echo "ERROR 200 $(_gql_msg "$out")" >&2; return 1
  fi
  printf '%s' "$out" | jq -r "$2"
}

# _gh_status_read [<issue number>]: the one query — $TRK_TMP/gh-status = {project, field, options: [{id, name}],
# issue, item, current} (null where absent; item = the issue's item in this project, current = its option id).
# return 0; 3 the project is not readable (null — a wrong github.project, or the token may not read it; the first
# error message in $TRK_TMP/gh-status-err); 1 an API error, or the issue missing (`ERROR …` on stderr). An error at
# another path (the issue's items in other projects) does not count when what is needed is there
_gh_status_read() {
  local q vars json out s=$TRK_TMP/gh-status
  : > "$TRK_TMP/gh-status-err"
  q="owner: $GH_PROJ_ROOT(login: \$o) { projectV2(number: \$n) { id field(name: \$f) { ... on ProjectV2SingleSelectField { id name options { id name } } } } }"
  vars='$o: String!, $n: Int!, $f: String!'
  if [ -n "${1:-}" ]; then
    q="$q issue: repository(owner: \$ro, name: \$rn) { issue(number: \$i) { id projectItems(first: 100) { nodes { id project { id } fieldValueByName(name: \$f) { ... on ProjectV2ItemFieldSingleSelectValue { optionId } } } } } }"
    vars="$vars"', $ro: String!, $rn: String!, $i: Int!'
  fi
  json=$(mktemp "$TRK_TMP/gql.XXXXXX")
  jq -n --arg q "query($vars) { $q }" --arg o "$GH_PROJ_OWNER" --argjson n "$GH_PROJ_NUMBER" \
    --arg f "$CFG_GITHUB_STATUS_FIELD" --arg ro "${CFG_TRACKER_PROJECT%%/*}" --arg rn "${CFG_TRACKER_PROJECT#*/}" \
    --arg i "${1:-}" '{query: $q, variables: ({o: $o, n: $n, f: $f}
                        + (if $i != "" then {ro: $ro, rn: $rn, i: ($i | tonumber)} else {} end))}' > "$json"
  out=$(api POST /graphql "$json") || return 1
  printf '%s' "$out" | jq -c '(.data.owner.projectV2 // null) as $p | (.data.issue.issue // null) as $is
    | ([$is.projectItems.nodes[]? | select(. != null and .project.id != null and .project.id == $p.id)][0]) as $it
    | {project: $p.id, field: ($p.field.id // null), options: [$p.field.options[]? | {id, name}],
       issue: ($is.id // null), item: ($it.id // null), current: ($it.fieldValueByName.optionId // null)}' > "$s" 2>/dev/null \
    || { echo "ERROR 200 not a JSON answer: $(mask "$(printf '%s' "$out" | head -c 200 | tr '\t\r\n' '   ')")" >&2; return 1; }
  if [ -z "$(jq -r '.project // empty' "$s")" ]; then _gql_msg "$out" > "$TRK_TMP/gh-status-err"; return 3; fi
  if [ -n "${1:-}" ] && [ -z "$(jq -r '.issue // empty' "$s")" ]; then echo "ERROR 200 $(_gql_msg "$out")" >&2; return 1; fi
  return 0
}

# the options of the field as status options {id: option id, names: [name, id], label: name}; the item's current option
# gets the id "-" (status_move: no call)
_gh_options() {
  jq -c '.current as $c | [.options[] | {id: (if .id == $c then "-" else .id end), names: [.name, .id], label: .name}]' \
    "$TRK_TMP/gh-status"
}

# the hooks of tracker-lib's status_move (each runs in a subshell: the query's answer is kept in $TRK_TMP); the project
# not readable or no such field → no option, so the shared WARN, its reason in the where text
tracker_status_options() {
  local rc
  _gh_status_read "$1"; rc=$?
  case "$rc" in 0) _gh_options ;; 3) printf '[]' ;; *) return 1 ;; esac
}
tracker_status_where() {
  printf 'an option of field %s in project %s' "$CFG_GITHUB_STATUS_FIELD" "$GH_PROJ"
  if [ -s "$TRK_TMP/gh-status-err" ]; then printf ' (the project is not readable: %s)' "$(cat "$TRK_TMP/gh-status-err")"
  elif [ -s "$TRK_TMP/gh-status" ] && [ -z "$(jq -r '.field // empty' "$TRK_TMP/gh-status")" ]; then
    printf ' (no single-select field of that name there)'
  fi
}
tracker_status_apply() {
  local item
  item=$(jq -r '.item // empty' "$TRK_TMP/gh-status")
  [ -n "$item" ] || item=$(_gh_add_item "$(jq -r '.issue // empty' "$TRK_TMP/gh-status")") || return 1
  _gh_set_option "$item" "$2"
}

# _gh_add_item <content node id>: addProjectV2ItemById → the item's id
_gh_add_item() {
  local json
  json=$(mktemp "$TRK_TMP/gql.XXXXXX")
  jq -n --arg p "$(jq -r .project "$TRK_TMP/gh-status")" --arg c "$1" \
    '{query: "mutation($p: ID!, $c: ID!) { addProjectV2ItemById(input: {projectId: $p, contentId: $c}) { item { id } } }",
      variables: {p: $p, c: $c}}' > "$json"
  _gql_mutate "$json" '.data.addProjectV2ItemById.item.id'
}

# _gh_set_option <item id> <option id>: updateProjectV2ItemFieldValue of github.status_field
_gh_set_option() {
  local json
  json=$(mktemp "$TRK_TMP/gql.XXXXXX")
  jq -n --arg p "$(jq -r .project "$TRK_TMP/gh-status")" --arg i "$1" --arg f "$(jq -r .field "$TRK_TMP/gh-status")" --arg o "$2" \
    '{query: "mutation($p: ID!, $i: ID!, $f: ID!, $o: String!) { updateProjectV2ItemFieldValue(input: {projectId: $p, itemId: $i, fieldId: $f, value: {singleSelectOptionId: $o}}) { projectV2Item { id } } }",
      variables: {p: $p, i: $i, f: $f, o: $o}}' > "$json"
  _gql_mutate "$json" '.data.updateProjectV2ItemFieldValue.projectV2Item.id' >/dev/null
}

# the doctor's check of the status keys against the field's options (one query); github.project empty → nothing
verb_status_check() {
  local rc
  [ -n "$GH_PROJ" ] || return 0
  _gh_status_read; rc=$?
  case "$rc" in
    0) ;;
    3) echo "ERROR 200 $(cat "$TRK_TMP/gh-status-err")" >&2; exit 1 ;;
    *) exit 1 ;;
  esac
  if [ -z "$(jq -r '.field // empty' "$TRK_TMP/gh-status")" ]; then
    echo "ERROR 200 project $GH_PROJ has no single-select field '$CFG_GITHUB_STATUS_FIELD' (github.status_field)" >&2; exit 1
  fi
  status_report "$(_gh_options)" use "$(tracker_status_where)"
}

# _create_status <issue node id>: status.todo and github.project set → the new issue joins the project with the first
# candidate that is an option of the field; after the issue was created, so none or any failure is a WARN (exit 0)
_create_status() {
  local todo rc pick item
  todo=$(status_value todo)
  [ -n "$todo" ] && [ -n "$GH_PROJ" ] || return 0
  _gh_status_read 2>"$TRK_TMP/todo.err"; rc=$?
  case "$rc" in
    0) ;;
    3) echo "WARN status.todo: project $GH_PROJ is not readable ($(cat "$TRK_TMP/gh-status-err")) — the new issue is not in it" >&2; return 0 ;;
    *) echo "WARN status.todo: $(head -n 1 "$TRK_TMP/todo.err") — the new issue is not in project $GH_PROJ" >&2; return 0 ;;
  esac
  pick=$(status_pick "$(_gh_options)" "$todo"); pick=${pick%%$'\t'*}
  if [ -z "$pick" ]; then
    echo "WARN status.todo: none of '$todo' is $(tracker_status_where) — the new issue is not in the project" >&2; return 0
  fi
  if item=$(_gh_add_item "$1" 2>"$TRK_TMP/todo.err") && _gh_set_option "$item" "$pick" 2>"$TRK_TMP/todo.err"; then return 0; fi
  echo "WARN status.todo: not set on the new issue in project $GH_PROJ — $(head -n 1 "$TRK_TMP/todo.err")" >&2
  return 0
}

verb_comment() {
  local json out
  json=$(mktemp "$TRK_TMP/comment.XXXXXX")
  jq -Rs '{body: .}' "$2" > "$json" || exit 1
  out=$(api POST "$REPO/issues/$1/comments" "$json") || exit 1
  printf '%s' "$out" | jq -r '.created_at'
}

verb_mr_open() {
  local items
  items=$(api_pages "$REPO/pulls?state=open") || exit 1
  # an archive MR (E10) is housekeeping: outside wip.max_open_mrs
  printf '%s' "$items" | jq --arg p "$CFG_BRANCH_PREFIX" '[.[] | select(.head.ref | startswith($p))
    | select((.head.ref | endswith("-archive")) and ((.title // "") | startswith("docs: archive ")) | not)] | length'
}

# _pr_of <branch>: the open pull request whose head is <branch> (one JSON object; empty when none)
_pr_of() {
  local items
  items=$(api GET "$REPO/pulls?state=open&head=$(uri "${CFG_TRACKER_PROJECT%%/*}:$1")&per_page=100") || return 1
  printf '%s' "$items" | jq -c --arg b "$1" '[.[] | select(.head.ref == $b)][0] // empty'
}

verb_mr_create() {
  local branch=$1 base=$2 title=$3 file=$4 draft=${5:-} pr json out
  pr=$(_pr_of "$branch") || exit 1
  json=$(mktemp "$TRK_TMP/pr.XXXXXX")
  if [ -n "$pr" ]; then
    jq -Rs --arg t "$title" --arg base "$base" '{title: $t, body: ., base: $base}' "$file" > "$json" || exit 1
    out=$(api PATCH "$REPO/pulls/$(printf '%s' "$pr" | jq -r .number)" "$json") || exit 1
  else
    jq -Rs --arg t "$title" --arg h "$branch" --arg base "$base" --arg d "$draft" \
      '{title: $t, head: $h, base: $base, body: ., draft: ($d == "--draft")}' "$file" > "$json" || exit 1
    out=$(api POST "$REPO/pulls" "$json") || exit 1
  fi
  printf '%s' "$out" | jq -r '"\(.number)\t\(.html_url)"'
}

# a draft leaves the draft state only through GraphQL (the REST API cannot change `draft`)
verb_mr_ready() {
  local pr json out
  pr=$(_pr_of "$1") || exit 1
  [ -n "$pr" ] || return 0
  if [ "$(printf '%s' "$pr" | jq -r '.draft // false')" = true ]; then
    json=$(mktemp "$TRK_TMP/ready.XXXXXX")
    printf '%s' "$pr" | jq '{query: "mutation($id: ID!) { markPullRequestReadyForReview(input: {pullRequestId: $id}) { pullRequest { number } } }",
                             variables: {id: .node_id}}' > "$json"
    out=$(api POST /graphql "$json") || exit 1
    if printf '%s' "$out" | jq -e '(.errors // []) | length > 0' >/dev/null 2>&1; then
      echo "ERROR 200 $(printf '%s' "$out" | jq -c .errors | head -c 200)" >&2; exit 1
    fi
  fi
  printf '%s' "$pr" | jq -r '"\(.number)\t\(.html_url)"'
}

verb_create() {
  local json out a
  local IFS=,
  for a in $3; do [ -z "$a" ] || ensure_label "$a" || exit 1; done
  unset IFS
  json=$(mktemp "$TRK_TMP/issue.XXXXXX")
  jq -Rs --arg t "$1" --arg l "$3" '{title: $t, body: ., labels: ($l | split(",") | map(select(. != "")))}' "$2" > "$json" || exit 1
  out=$(api POST "$REPO/issues" "$json") || exit 1
  printf '%s' "$out" | jq -r '.number'
  _create_status "$(printf '%s' "$out" | jq -r '.node_id // empty')"
}

verb_whoami() {
  local me
  me=$(api GET /user) || exit 1
  printf '%s' "$me" | jq -r 'if type == "object" then .login // empty else empty end'
}

# yes when a ruleset rule (pull_request or update) or classic protection (a required review, push restrictions, a
# locked branch — with enforce_admins: reading classic protection needs admin, and an admin otherwise bypasses it)
# keeps a direct push out; no when the branch is unprotected; unknown when the token may not read what applies
verb_base_protected() {
  local b=$1 rules rc rules_ok=0 br prot
  rules=$(API_ALLOW="403 404" api GET "$REPO/rules/branches/$(uri "$b")"); rc=$?
  case "$rc" in
    0) rules_ok=1
       if printf '%s' "$rules" | jq -e '[.[]?.type] | any(. == "pull_request" or . == "update")' >/dev/null 2>&1; then
         echo yes; return 0
       fi ;;
    4) ;;
    *) exit 1 ;;
  esac
  br=$(API_ALLOW="403 404" api GET "$REPO/branches/$(uri "$b")"); rc=$?
  case "$rc" in 0) ;; 4) echo unknown; return 0 ;; *) exit 1 ;; esac
  if [ "$(printf '%s' "$br" | jq -r '.protected // false')" != true ]; then
    if [ "$rules_ok" = 1 ]; then echo no; else echo unknown; fi
    return 0
  fi
  prot=$(API_ALLOW="403 404" api GET "$REPO/branches/$(uri "$b")/protection"); rc=$?
  case "$rc" in
    0) printf '%s' "$prot" | jq -r 'if (.enforce_admins.enabled // false) | not then "no"
         elif .required_pull_request_reviews != null or .restrictions != null or (.lock_branch.enabled // false) then "yes"
         else "no" end' ;;
    4) if [ "$rules_ok" = 1 ] && printf '%s' "$prot" | grep -qi 'not protected'; then echo no; else echo unknown; fi ;;
    *) exit 1 ;;
  esac
}

# --- review and CI feedback (docs/autopilot.md#review-and-ci-feedback) ---------------------------------------------
# _pr_any <branch>: the newest pull request of <branch> in any state (one JSON object; empty when none)
_pr_any() {
  local items
  items=$(api GET "$REPO/pulls?state=all&head=$(uri "${CFG_TRACKER_PROJECT%%/*}:$1")&per_page=100") || return 1
  printf '%s' "$items" | jq -c --arg b "$1" '[.[] | select(.head.ref == $b)] | max_by(.number) // empty'
}

# the audit checksum (docs/autopilot.md#audit-log): verifying after the merge is the usual case, so any state
verb_mr_body() {
  local pr
  pr=$(_pr_any "$1") || exit 1
  [ -z "$pr" ] || printf '%s' "$pr" | jq -r '.body // empty'
}

# _checks <sha>: the check runs and the commit statuses of <sha> into $TRK_TMP/runs and $TRK_TMP/status
_checks() {
  api GET "$REPO/commits/$1/check-runs?per_page=100" > "$TRK_TMP/runs" || return 1
  api GET "$REPO/commits/$1/status" > "$TRK_TMP/status" || return 1
}
# a check run or a status that failed (a cancelled, skipped or neutral run is no failure)
CI_DEFS='
def run_failed: .conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "startup_failure";
def status_failed: .state == "failure" or .state == "error";
'

verb_mr_status() {
  local pr state mergeable=unknown one ci
  pr=$(_pr_any "$1") || exit 1
  if [ -z "$pr" ]; then printf 'none\tnone\tunknown\t-\n'; return 0; fi
  state=$(printf '%s' "$pr" | jq -r 'if .state == "open" then "open" elif .merged_at != null then "merged" else "closed" end')
  if [ "$state" = open ]; then
    # the list leaves mergeable out; GitHub computes it in the background (null until then → unknown)
    one=$(api GET "$REPO/pulls/$(printf '%s' "$pr" | jq -r .number)") || exit 1
    mergeable=$(printf '%s' "$one" | jq -r 'if .mergeable == true then "yes" elif .mergeable == false then "no" else "unknown" end')
  fi
  _checks "$(printf '%s' "$pr" | jq -r .head.sha)" || exit 1
  ci=$(jq -rn --slurpfile r "$TRK_TMP/runs" --slurpfile s "$TRK_TMP/status" "$CI_DEFS"'
    ([$r[0].check_runs[]? | {done: (.status == "completed"), bad: run_failed}]
     + [$s[0].statuses[]? | {done: (.state != "pending"), bad: status_failed}]) as $all
    | if ($all | length) == 0 then "none" elif any($all[]; .bad) then "failed"
      elif any($all[]; .done | not) then "running" else "success" end')
  printf '%s\t%s\t%s\t%s\n' "$state" "$ci" "$mergeable" "$(printf '%s' "$pr" | jq -r .html_url)"
}

# review threads: REST has no resolved state of a review comment, so the threads come from GraphQL
verb_mr_comments() {
  local pr json out
  pr=$(_pr_of "$1") || exit 1
  [ -n "$pr" ] || return 0
  json=$(mktemp "$TRK_TMP/threads.XXXXXX")
  printf '%s' "$pr" | jq --arg o "${CFG_TRACKER_PROJECT%%/*}" --arg r "${CFG_TRACKER_PROJECT#*/}" '
    {query: "query($o: String!, $r: String!, $n: Int!) { repository(owner: $o, name: $r) { pullRequest(number: $n) { reviewThreads(first: 100) { nodes { isResolved path line originalLine comments(first: 100) { nodes { databaseId author { login } createdAt path line originalLine body } } } } } } }",
     variables: {o: $o, r: $r, n: .number}}' > "$json"
  out=$(api POST /graphql "$json") || exit 1
  if printf '%s' "$out" | jq -e '(.errors // []) | length > 0' >/dev/null 2>&1; then
    echo "ERROR 200 $(printf '%s' "$out" | jq -c .errors | head -c 200)" >&2; exit 1
  fi
  printf '%s' "$out" | jq -r --arg since "$2" "$JQ_DEFS"'
    ($since | epoch) as $s
    | .data.repository.pullRequest.reviewThreads.nodes[]? | select(.isResolved | not) | . as $t
    | $t.comments.nodes[] | select((.createdAt | epoch) > $s)
    | (.path // $t.path) as $p | (.line // .originalLine // $t.line // $t.originalLine) as $l
    | [(.databaseId | tostring), (.author.login // "ghost"), .createdAt,
       (if $p == null then "-" elif $l == null then $p else "\($p):\($l)" end), ((.body // "") | esc)]
    | join("\t")'
  [ "${CFG_REWORK_COMMENTS:-threads}" = all ] || return 0
  _pr_talk "$(printf '%s' "$pr" | jq -r .number)" "$2" || exit 1
}

# _pr_talk <number> <since> (rework.comments = all; the endpoints to verify live): the review summaries
# (CHANGES_REQUESTED or COMMENTED, a non-empty body, submitted after <since>) as `review-<id>`, then the PR conversation
# comments (created after <since>; a body starting /regent or Regent autopilot, or holding the runner's own rework reply
# line, left out) as `comment-<id>` — path `-`
_pr_talk() {
  local items
  items=$(api_pages "$REPO/pulls/$1/reviews") || return 1
  printf '%s' "$items" | jq -r --arg since "$2" "$JQ_DEFS"'
    ($since | epoch) as $s | .[]
    | select(.state == "CHANGES_REQUESTED" or .state == "COMMENTED") | select((.body // "") | test("\\S"))
    | select(.submitted_at != null) | select((.submitted_at | epoch) > $s)
    | ["review-\(.id)", (.user.login // "ghost"), .submitted_at, "-", (.body | esc)] | join("\t")'
  items=$(api_pages "$REPO/issues/$1/comments?since=$(uri "$2")") || return 1
  printf '%s' "$items" | jq -r --arg since "$2" "$JQ_DEFS"'
    ($since | epoch) as $s | .[] | select((.created_at | epoch) > $s)
    | select((.body // "") | sub("^\\s+"; "") | (startswith("/regent") or startswith("Regent autopilot")) | not)
    | select((.body // "") | test("(^|\n)Regent autopilot, rework round [0-9]+ ") | not)
    | ["comment-\(.id)", (.user.login // "ghost"), .created_at, "-", ((.body // "") | esc)] | join("\t")'
}

# _talk_reply <number> <review-id|comment-id> <file>: GitHub has no thread for a review summary or a conversation
# comment — a PR conversation comment: `> <the original's first line, 200 characters>`, a blank line, the file
_talk_reply() {
  local n=$1 id=$2 orig json out
  case "${id#*-}" in ''|*[!0-9]*) die_usage "'$id' is not a comment id" ;; esac
  case "$id" in
    review-*) orig=$(api GET "$REPO/pulls/$n/reviews/${id#review-}") || exit 1 ;;
    *) orig=$(api GET "$REPO/issues/comments/${id#comment-}") || exit 1 ;;
  esac
  json=$(mktemp "$TRK_TMP/reply.XXXXXX")
  jq -Rs --arg q "$(printf '%s' "$orig" | jq -r '(.body // "") | split("\n") | map(gsub("\r"; "")) | map(select(test("\\S")))
      | (.[0] // "") | .[0:200]')" '{body: ("> " + $q + "\n\n" + .)}' "$3" > "$json" || exit 1
  out=$(api POST "$REPO/issues/$n/comments" "$json") || exit 1
  printf '%s' "$out" | jq -r '.created_at'
}

# a reply goes to the thread's first comment (GitHub refuses a reply to a reply)
verb_mr_reply() {
  local pr c root json out
  pr=$(_pr_of "$1") || exit 1
  [ -n "$pr" ] || { echo "ERROR 404 no open pull request of $1" >&2; exit 1; }
  case "$2" in review-*|comment-*) _talk_reply "$(printf '%s' "$pr" | jq -r .number)" "$2" "$3"; return ;; esac
  c=$(api GET "$REPO/pulls/comments/$2") || exit 1
  root=$(printf '%s' "$c" | jq -r '.in_reply_to_id // .id')
  json=$(mktemp "$TRK_TMP/reply.XXXXXX")
  jq -Rs '{body: .}' "$3" > "$json" || exit 1
  out=$(api POST "$REPO/pulls/$(printf '%s' "$pr" | jq -r .number)/comments/$root/replies" "$json") || exit 1
  printf '%s' "$out" | jq -r '.created_at'
}

# failing check runs and commit statuses of the head; a GitHub Actions job's log through its download redirect,
# another app's check run its output text, a status its description and link
verb_ci_log() {
  local pr id kind name log rc
  pr=$(_pr_of "$1") || exit 1
  [ -n "$pr" ] || return 0
  _checks "$(printf '%s' "$pr" | jq -r .head.sha)" || exit 1
  jq -rn --slurpfile r "$TRK_TMP/runs" --slurpfile s "$TRK_TMP/status" "$JQ_DEFS$CI_DEFS"'
    ($r[0].check_runs[]? | select(run_failed) | [(.id | tostring), (if .app.slug == "github-actions" then "actions" else "run" end), (.name | oneline)]),
    ($s[0].statuses[]? | select(status_failed) | ["-", "status", (.context | oneline)])
    | join("\t")' > "$TRK_TMP/failing"
  cut -f3 "$TRK_TMP/failing"
  while IFS="$(printf '\t')" read -r id kind name; do
    [ -n "$name" ] || continue
    printf '\n--- %s ---\n' "$name"
    case "$kind" in
      actions)
        log=$(API_FOLLOW=1 API_ALLOW="403 404 410" api GET "$REPO/actions/jobs/$id/logs"); rc=$?
        case "$rc" in
          0) printf '%s\n' "$log" | log_tail ;;
          4) echo "(the log is not readable with this token — give it Actions: read)" ;;
          *) exit 1 ;;
        esac ;;
      run) jq -r --arg id "$id" '.check_runs[] | select((.id | tostring) == $id) | .output
             | [.title, .summary, .text] | map(select(. != null and . != "")) | join("\n")' "$TRK_TMP/runs" | log_tail ;;
      status) jq -r --arg c "$name" '[.statuses[] | select(.context == $c)][0] | "\(.description // "") \(.target_url // "")"' \
                "$TRK_TMP/status" ;;
    esac
  done < "$TRK_TMP/failing"
}

# merged pull requests of autopilot's branches (docs/autopilot.md#archive-after-merge): GitHub lists them only among
# the closed ones, by update time
verb_mr_merged() {
  api_merged "$REPO/pulls?state=closed&sort=updated&direction=desc" \
    '.[] | select(.merged_at != null) | select(.head.ref | startswith($p)) | [.head.ref, .merged_at] | @tsv' || exit 1
}

tracker_main "$@"
