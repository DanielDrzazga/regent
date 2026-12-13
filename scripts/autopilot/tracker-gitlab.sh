#!/usr/bin/env bash
# tracker-gitlab.sh — the autopilot tracker adapter for GitLab issues (REST v4, https://<tracker.host>/api/v4).
#
# One interface for all trackers (docs/autopilot.md → Tracker adapters). Reads ai/autopilot.conf of the current
# directory: tracker.host, tracker.project = the project path (group/name, URL-encoded by the adapter) or its
# numeric id, label (the opt-in label), branch_prefix, status.todo / .working / .review / .parked (the board column
# labels a new issue gets and an issue moves between). A key is the issue's iid (the number shown in the project).
#
# Usage (in the project root):  bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot/tracker-gitlab.sh <verb> [args]
#   list                    open issues with the label, every page:
#                           key <TAB> author <TAB> labels(comma) <TAB> created(ISO) <TAB> title <TAB> updated(ISO)
#                           <TAB> native: the issue's issue_type (issue, incident, task, test_case …)
#   labeled <label>         open issues carrying <label>: key <TAB> author
#   show <key>              title, blank line, description
#   state <key>             open | closed of the issue (GET /projects/{id}/issues/{iid}: opened → open); none when it
#                           does not exist (404)
#   comments <key> <since>  author <TAB> created <TAB> body (one line, \n escaped) of the notes newer than <since>;
#                           system notes (label changes and the like) are left out
#   label <key> +a -b …     add / remove labels; a missing label is created in the project first. Then tracker-lib's
#                           status_move: when an added runner label calls for a state whose status.<state> is not off,
#                           GET /projects/{id}/labels?include_ancestor_groups=true (every page; group labels too) — the
#                           first candidate that is a label (name case-insensitive, or the numeric label id) — and,
#                           unless the issue (the PUT's answer) carries it and no other status label, one PUT
#                           {add_labels: it, remove_labels: every other label the issue carries that matches any
#                           candidate of a status.* key not off} (explicit: scoped-label exclusivity is a Premium
#                           feature); a status label is never created — none in the project → the WARN, exit 0
#                           (labels only)
#   comment <key> <file>    post the file as a note; prints its created time
#   mr-open <key>           the number of open merge requests whose source branch starts with branch_prefix — not
#                           an archive MR (branch ending in -archive and title starting `docs: archive `: outside wip)
#   mr-create <branch> <base> <title> <description-file> [--draft]
#                           POST a merge request (--draft: the title gets the `Draft: ` prefix), or PUT the title,
#                           description and target of the open one of <branch> (e.g. the one a push with
#                           `-o merge_request.create` opened); prints iid <TAB> web_url
#   mr-ready <branch>       drop the draft prefix from the title of the open merge request of <branch>; prints
#                           iid <TAB> web_url, nothing when none
#   create <title> <file> <labels>
#                           POST /projects/{id}/issues (title, the file as description, labels); prints the new iid.
#                           status.todo set: the labels listing (as in label) first, the first candidate that is a
#                           label joins the labels; none → `WARN status.todo: …` on stderr, created without it
#   whoami                  GET /user → username
#   base-protected <branch> GET /projects/{id}/repository/branches/{b}: can_push (the token user's own right to
#                           push there) false → yes, true → no; a 403/404 or no can_push → unknown
#   mr-status <branch>      the newest merge request of <branch> (state=all), then GET …/merge_requests/{iid}: state
#                           <TAB> ci (head_pipeline.status) <TAB> mergeable (has_conflicts, merge_status) <TAB> web_url
#   mr-comments <branch> <since>
#                           the notes of the open merge request's discussions that are resolvable and not resolved:
#                           id <TAB> author <TAB> created <TAB> path:line <TAB> body, newer than <since>
#   mr-reply <branch> <id> <file>
#                           POST …/merge_requests/{iid}/discussions/{the discussion of note <id>}/notes; prints its
#                           created time
#   mr-body <branch>        the description of the newest merge request of <branch> in any state, merged ones too
#                           (_mr_any: GET /projects/{id}/merge_requests?state=all&source_branch={b} → the highest
#                           iid's .description); nothing when none — `autopilot.sh audit verify` reads it (to verify
#                           live)
#   mr-merged               the merged merge requests whose source branch starts with branch_prefix: branch <TAB>
#                           merged_at, newest merge first, at most 50 (GET /projects/{id}/merge_requests?state=merged
#                           &order_by=updated_at&sort=desc, page by page)
#   ci-log <branch>         the failed jobs of the head pipeline (GET …/pipelines/{id}/jobs?scope[]=failed): names,
#                           then per job `--- <name> ---` and the last 200 lines of GET …/jobs/{id}/trace
#   status-check            doctor: the labels listing (as in label), then tracker-lib's status_report against the
#                           project's labels
# The board column is a label (a board list of that label); GitLab's Premium work-item Status field is not used.
# Environment: REGENT_TRACKER_TOKEN — a personal, project or group access token with the `api` scope
#   (PRIVATE-TOKEN header); REGENT_TRACKER_PAGE_SIZE, REGENT_TRACKER_MAX — paging (scripts/autopilot/tracker-lib.sh).
# Exit codes: 0 ok · 1 API error (`ERROR <status> <text>` on stderr) · 2 usage, config or a missing token.

set -u
umask 077
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/tracker-lib.sh"

tracker_url() { printf 'https://%s/api/v4%s' "$CFG_TRACKER_HOST" "$1"; }
tracker_headers() { printf '%s\n' "PRIVATE-TOKEN: $REGENT_TRACKER_TOKEN" "User-Agent: regent-autopilot"; }
tracker_key_ok() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
tracker_check_config() {
  case "$CFG_TRACKER_HOST" in
    ''|*[!A-Za-z0-9.:-]*) die_usage "tracker.host '$CFG_TRACKER_HOST' is not a host name (gitlab needs one, e.g. gitlab.com)" ;;
  esac
  PROJ="/projects/$(uri "$CFG_TRACKER_PROJECT")"
}

# _issues <label>: the open issues carrying <label>, every page (one JSON array)
_issues() {
  local items
  items=$(api_pages "$PROJ/issues?state=opened&labels=$(uri "$1")&order_by=created_at&sort=asc") || return 1
  printf '%s' "$items" | jq --arg label "$1" '[.[] | select(.state == "opened") | select(.labels | index($label))]'
}

verb_list() {
  local items
  items=$(_issues "$CFG_LABEL") || exit 1
  printf '%s' "$items" | jq -r "$JQ_DEFS"'
    .[] | [(.iid | tostring), .author.username, (.labels | join(",")), .created_at, (.title | oneline),
           (.updated_at // .created_at), ([.issue_type] | native)]
    | join("\t")'
}

verb_labeled() {
  local items
  items=$(_issues "$1") || exit 1
  printf '%s' "$items" | jq -r '.[] | [(.iid | tostring), .author.username] | join("\t")'
}

verb_show() {
  local issue
  issue=$(api GET "$PROJ/issues/$1") || exit 1
  printf '%s' "$issue" | jq -r '.title, "", (.description // "")'
}

verb_state() {
  local issue rc
  issue=$(API_ALLOW=404 api GET "$PROJ/issues/$1"); rc=$?
  case "$rc" in
    0) printf '%s' "$issue" | jq -r 'if .state == "closed" then "closed" else "open" end' ;;
    4) echo none ;;
    *) exit 1 ;;
  esac
}

verb_comments() {
  local items
  items=$(api_pages "$PROJ/issues/$1/notes?order_by=created_at&sort=asc") || exit 1
  printf '%s' "$items" | jq -r --arg since "$2" "$JQ_DEFS"'
    ($since | epoch) as $s | .[] | select(.system | not) | select((.created_at | epoch) > $s)
    | [.author.username, .created_at, ((.body // "") | esc)] | join("\t")'
}

# ensure_label <name>: create it in the project when GET says 404
ensure_label() {
  local rc json
  API_ALLOW=404 api GET "$PROJ/labels/$(uri "$1")" >/dev/null; rc=$?
  case "$rc" in
    0) return 0 ;;
    4) json=$(mktemp "$TRK_TMP/label.XXXXXX")
       jq -n --arg n "$1" '{name: $n, color: "#6f42c1", description: "Regent autopilot"}' > "$json"
       api POST "$PROJ/labels" "$json" >/dev/null ;;
    *) return 1 ;;
  esac
}

# the project's labels, group labels included (every page); as status options {id: name, names: [name, id], label}
_labels() { api_pages "$PROJ/labels?include_ancestor_groups=true"; }
_label_options() { jq -c '[.[]? | {id: .name, names: [.name, (.id | tostring)], label: .name}]'; }
_label_where() { printf 'a label of project %s' "$CFG_TRACKER_PROJECT"; }

# the status hooks of tracker-lib's status_move: the project's labels (kept for apply: every status label); the move —
# add the target, remove every other label the issue carries (GITLAB_ISSUE_LABELS, from the label PUT) that matches
# any candidate of a status.* state not off (status_pick's matching; the target state's other candidates too); none to
# change → no call
tracker_status_options() {
  local l
  l=$(_labels) || return 1
  printf '%s' "$l" | _label_options > "$TRK_TMP/status-options" || return 1
  cat "$TRK_TMP/status-options"
}
tracker_status_where() { _label_where; }
tracker_status_apply() {
  local k v cands="" json
  for k in todo working review parked; do
    v=$(status_value "$k")
    [ -z "$v" ] || cands="$cands,$v"
  done
  json=$(mktemp "$TRK_TMP/status.XXXXXX")
  printf '%s' "${GITLAB_ISSUE_LABELS:-[]}" | jq -c --arg t "$2" --arg c "$cands" --slurpfile os "$TRK_TMP/status-options" '
    def t: gsub("^\\s+|\\s+$"; "");
    . as $have
    | ($c | split(",") | map(t | ascii_downcase) | map(select(. != ""))) as $cs
    | [$os[0][]? | select(any(.names[]?; . != null and ((tostring | t | ascii_downcase) as $n | $cs | index($n)))) | .label]
      as $status
    | [$have[] | select(. != $t and (. as $x | $status | index($x)))] as $rm
    | {} + (if ($have | index($t)) then {} else {add_labels: $t} end)
         + (if ($rm | length) > 0 then {remove_labels: ($rm | unique | join(","))} else {} end)' > "$json" || return 1
  [ "$(cat "$json")" != '{}' ] || return 0
  api PUT "$PROJ/issues/$1" "$json" >/dev/null
}

verb_label() {
  local key=$1 a add="" remove="" json issue
  shift
  for a in "$@"; do
    case "$a" in
      +*) ensure_label "${a#+}" || exit 1; add="$add${add:+,}${a#+}" ;;
      -*) remove="$remove${remove:+,}${a#-}" ;;
    esac
  done
  json=$(mktemp "$TRK_TMP/labels.XXXXXX")
  jq -n --arg a "$add" --arg r "$remove" \
    '{} + (if $a != "" then {add_labels: $a} else {} end) + (if $r != "" then {remove_labels: $r} else {} end)' > "$json"
  issue=$(api PUT "$PROJ/issues/$key" "$json") || exit 1
  GITLAB_ISSUE_LABELS=$(printf '%s' "$issue" | jq -c '[.labels[]? | if type == "object" then .name else . end]' 2>/dev/null) \
    || GITLAB_ISSUE_LABELS='[]'
  status_move "$key" "$@"
}

# the doctor's check of the status keys against the project's labels (one listing)
verb_status_check() {
  local l
  l=$(_labels) || exit 1
  status_report "$(printf '%s' "$l" | _label_options)" use "$(_label_where)"
}

verb_comment() {
  local json out
  json=$(mktemp "$TRK_TMP/comment.XXXXXX")
  jq -Rs '{body: .}' "$2" > "$json" || exit 1
  out=$(api POST "$PROJ/issues/$1/notes" "$json") || exit 1
  printf '%s' "$out" | jq -r '.created_at'
}

verb_mr_open() {
  local items
  items=$(api_pages "$PROJ/merge_requests?state=opened") || exit 1
  # an archive MR (E10) is housekeeping: outside wip.max_open_mrs
  printf '%s' "$items" | jq --arg p "$CFG_BRANCH_PREFIX" '[.[] | select(.source_branch | startswith($p))
    | select((.source_branch | endswith("-archive")) and ((.title // "") | startswith("docs: archive ")) | not)] | length'
}

# _mr_of <branch>: the open merge request whose source branch is <branch> (one JSON object; empty when none)
_mr_of() {
  local items
  items=$(api GET "$PROJ/merge_requests?state=opened&source_branch=$(uri "$1")&per_page=100") || return 1
  printf '%s' "$items" | jq -c --arg b "$1" '[.[] | select(.source_branch == $b)][0] // empty'
}

# GitLab marks a draft by the title prefix
DRAFT_RE='^(\[draft\]|\(draft\)|draft:|draft -|wip:)[ \t]*'

verb_mr_create() {
  local branch=$1 base=$2 title=$3 file=$4 draft=${5:-} mr json out
  if [ "$draft" = --draft ]; then
    printf '%s' "$title" | jq -Rre --arg re "$DRAFT_RE" 'test($re; "i")' >/dev/null || title="Draft: $title"
  fi
  mr=$(_mr_of "$branch") || exit 1
  json=$(mktemp "$TRK_TMP/mr.XXXXXX")
  if [ -n "$mr" ]; then
    jq -Rs --arg t "$title" --arg base "$base" '{title: $t, description: ., target_branch: $base}' "$file" > "$json" || exit 1
    out=$(api PUT "$PROJ/merge_requests/$(printf '%s' "$mr" | jq -r .iid)" "$json") || exit 1
  else
    jq -Rs --arg t "$title" --arg s "$branch" --arg base "$base" \
      '{source_branch: $s, target_branch: $base, title: $t, description: ., remove_source_branch: false}' "$file" > "$json" || exit 1
    out=$(api POST "$PROJ/merge_requests" "$json") || exit 1
  fi
  printf '%s' "$out" | jq -r '"\(.iid)\t\(.web_url)"'
}

verb_mr_ready() {
  local mr title json out
  mr=$(_mr_of "$1") || exit 1
  [ -n "$mr" ] || return 0
  title=$(printf '%s' "$mr" | jq -r --arg re "$DRAFT_RE" '.title | sub($re; ""; "i")')
  if [ "$title" != "$(printf '%s' "$mr" | jq -r .title)" ] || [ "$(printf '%s' "$mr" | jq -r '.draft // false')" = true ]; then
    json=$(mktemp "$TRK_TMP/ready.XXXXXX")
    jq -n --arg t "$title" '{title: $t}' > "$json"
    out=$(api PUT "$PROJ/merge_requests/$(printf '%s' "$mr" | jq -r .iid)" "$json") || exit 1
    printf '%s' "$out" | jq -r '"\(.iid)\t\(.web_url)"'
  else
    printf '%s' "$mr" | jq -r '"\(.iid)\t\(.web_url)"'
  fi
}

# a new issue; status.todo set → its first candidate that is a label joins the labels (none: a WARN, without it)
verb_create() {
  local json out labels=$3 todo l pick
  todo=$(status_value todo)
  if [ -n "$todo" ]; then
    l=$(_labels) || exit 1
    pick=$(status_pick "$(printf '%s' "$l" | _label_options)" "$todo"); pick=${pick%%$'\t'*}
    if [ -n "$pick" ]; then labels="$labels${labels:+,}$pick"
    else echo "WARN status.todo: none of '$todo' is $(_label_where) — created without a status label" >&2; fi
  fi
  json=$(mktemp "$TRK_TMP/issue.XXXXXX")
  jq -Rs --arg t "$1" --arg l "$labels" '{title: $t, description: .} + (if $l != "" then {labels: $l} else {} end)' "$2" > "$json" || exit 1
  out=$(api POST "$PROJ/issues" "$json") || exit 1
  printf '%s' "$out" | jq -r '.iid'
}

verb_whoami() {
  local me
  me=$(api GET /user) || exit 1
  printf '%s' "$me" | jq -r 'if type == "object" then .username // empty else empty end'
}

# can_push of the branch is the token user's own right to push to it (protected branches and the user's role)
verb_base_protected() {
  local br rc
  br=$(API_ALLOW="403 404" api GET "$PROJ/repository/branches/$(uri "$1")"); rc=$?
  case "$rc" in 0) ;; 4) echo unknown; return 0 ;; *) exit 1 ;; esac
  printf '%s' "$br" | jq -r 'if .can_push == false then "yes" elif .can_push == true then "no" else "unknown" end'
}

# --- review and CI feedback (docs/autopilot.md#review-and-ci-feedback) ---------------------------------------------
# _mr_any <branch>: the newest merge request of <branch> in any state (one JSON object; empty when none)
_mr_any() {
  local items
  items=$(api GET "$PROJ/merge_requests?state=all&source_branch=$(uri "$1")&order_by=created_at&sort=desc&per_page=100") || return 1
  printf '%s' "$items" | jq -c --arg b "$1" '[.[] | select(.source_branch == $b)] | max_by(.iid) // empty'
}

# the audit checksum (docs/autopilot.md#audit-log): verifying after the merge is the usual case, so any state
verb_mr_body() {
  local mr
  mr=$(_mr_any "$1") || exit 1
  [ -z "$mr" ] || printf '%s' "$mr" | jq -r '.description // empty'
}

# the single merge request has head_pipeline and the merge status the list leaves out
verb_mr_status() {
  local mr one
  mr=$(_mr_any "$1") || exit 1
  if [ -z "$mr" ]; then printf 'none\tnone\tunknown\t-\n'; return 0; fi
  one=$(api GET "$PROJ/merge_requests/$(printf '%s' "$mr" | jq -r .iid)") || exit 1
  printf '%s' "$one" | jq -r '
    [(if .state == "opened" then "open" elif .state == "merged" then "merged" else "closed" end),
     ((.head_pipeline.status // "") as $p
      | if $p == "" or $p == "canceled" or $p == "skipped" then "none" elif $p == "success" then "success"
        elif $p == "failed" then "failed" else "running" end),
     (if .state != "opened" then "unknown"
      elif .has_conflicts == true or .detailed_merge_status == "conflict" or .merge_status == "cannot_be_merged" then "no"
      elif .merge_status == "can_be_merged" then "yes" else "unknown" end),
     .web_url] | join("\t")'
}

# the notes of resolvable discussions that are not resolved (a plain comment is not resolvable)
verb_mr_comments() {
  local mr items
  mr=$(_mr_of "$1") || exit 1
  [ -n "$mr" ] || return 0
  items=$(api_pages "$PROJ/merge_requests/$(printf '%s' "$mr" | jq -r .iid)/discussions") || exit 1
  printf '%s' "$items" | jq -r --arg since "$2" "$JQ_DEFS"'
    ($since | epoch) as $s | .[] | .notes[]? | select(.system | not)
    | select(.resolvable == true and .resolved != true) | select((.created_at | epoch) > $s)
    | (.position // {}) as $p | ($p.new_path // $p.old_path) as $f | ($p.new_line // $p.old_line) as $l
    | [(.id | tostring), .author.username, .created_at,
       (if $f == null then "-" elif $l == null then $f else "\($f):\($l)" end), ((.body // "") | esc)]
    | join("\t")'
}

verb_mr_reply() {
  local mr iid items did json out
  mr=$(_mr_of "$1") || exit 1
  [ -n "$mr" ] || { echo "ERROR 404 no open merge request of $1" >&2; exit 1; }
  iid=$(printf '%s' "$mr" | jq -r .iid)
  items=$(api_pages "$PROJ/merge_requests/$iid/discussions") || exit 1
  did=$(printf '%s' "$items" | jq -r --arg id "$2" '[.[] | select(any(.notes[]?; (.id | tostring) == $id)) | .id][0] // ""')
  [ -n "$did" ] || { echo "ERROR 404 no discussion of merge request $iid holds note $2" >&2; exit 1; }
  json=$(mktemp "$TRK_TMP/reply.XXXXXX")
  jq -Rs '{body: .}' "$3" > "$json" || exit 1
  out=$(api POST "$PROJ/merge_requests/$iid/discussions/$did/notes" "$json") || exit 1
  printf '%s' "$out" | jq -r '.created_at'
}

# the failed jobs of the open merge request's head pipeline and their traces
verb_ci_log() {
  local mr one pid jobs id name log rc
  mr=$(_mr_of "$1") || exit 1
  [ -n "$mr" ] || return 0
  one=$(api GET "$PROJ/merge_requests/$(printf '%s' "$mr" | jq -r .iid)") || exit 1
  pid=$(printf '%s' "$one" | jq -r '.head_pipeline.id // ""')
  [ -n "$pid" ] || return 0
  jobs=$(api_pages "$PROJ/pipelines/$pid/jobs?scope%5B%5D=failed") || exit 1
  printf '%s' "$jobs" | jq -r "$JQ_DEFS"'.[] | select(.status == "failed") | [(.id | tostring), (.name | oneline)] | join("\t")' \
    > "$TRK_TMP/failing"
  cut -f2 "$TRK_TMP/failing"
  while IFS="$(printf '\t')" read -r id name; do
    [ -n "$name" ] || continue
    printf '\n--- %s ---\n' "$name"
    log=$(API_ALLOW="403 404" api GET "$PROJ/jobs/$id/trace"); rc=$?
    case "$rc" in
      0) printf '%s\n' "$log" | log_tail ;;
      4) echo "(the log is not readable with this token)" ;;
      *) exit 1 ;;
    esac
  done < "$TRK_TMP/failing"
}

# merged merge requests of autopilot's branches (docs/autopilot.md#archive-after-merge)
verb_mr_merged() {
  api_merged "$PROJ/merge_requests?state=merged&order_by=updated_at&sort=desc" \
    '.[] | select(.source_branch | startswith($p)) | [.source_branch, (.merged_at // .updated_at // "")] | @tsv' || exit 1
}

tracker_main "$@"
