#!/usr/bin/env bash
# tracker-lib.sh — the part the four tracker adapters share: config, the `api` function, paging, jq helpers.
#
# Sourced by scripts/autopilot/tracker-github.sh, tracker-gitlab.sh, tracker-trello.sh and tracker-jira.sh (not run on
# its own).
# The adapter defines two functions before it calls tracker_main:
#   tracker_url <path>     the full URL of an API path (Trello adds the key and token query parameters here)
#   tracker_headers        the request headers, one per line (the auth header among them)
# and one function per verb: verb_list (its last column the native values — JQ_DEFS native), verb_labeled (takes a
# label name, not a key), verb_show, verb_state, verb_comments,
# verb_label, verb_comment, verb_mr_open, verb_mr_create, verb_mr_ready, verb_mr_status, verb_mr_comments,
# verb_mr_reply, verb_ci_log (the MR verbs take a branch, which must start with branch_prefix, not a key),
# verb_mr_merged (no argument), verb_mr_body (a branch),
# verb_create (a title, a body file, labels — no key), verb_whoami, verb_base_protected (a branch — the base
# branch, so no prefix); optionally verb_issue_types (Jira: the doctor's `issue-types`, no argument) and
# verb_status_check (all four: the doctor's `status-check`, no argument).
# An adapter that moves the task's status (all four; GitHub with github.project) calls status_move at the end of
# verb_label and defines:
#   tracker_status_options <key>  the targets the task can go to, as a JSON array of {id, names: [...], label} (an
#                                 id "-" = where the task is: no call); return 1 on an API error
#   tracker_status_where <key>    what the candidates were matched against, for the WARN (an open list of board X)
#   tracker_status_apply <key> <id>  the move itself; return 1 on an API error
# The token goes to curl through its config on stdin (`--config -`), never on a command line: `ps` and a logged
# command show only the curl options below. An error text has the token, the Trello key and TRK_MASK (an adapter's
# derived secret, e.g. Jira's Basic value) masked.
#
# Functions:
#   api <method> <path> [json-file]  one HTTP call: curl --fail-with-body --silent --show-error --max-time 30;
#                         the body on stdout. HTTP >= 400 → `ERROR <status> <first 200 chars>` on stderr, return 1
#                         — except a status named in API_ALLOW (e.g. API_ALLOW=404, or "403 404"): body on
#                         stdout, return 4. API_FOLLOW=1: follow a redirect (-L; curl drops the auth header on
#                         another host) — a job log's download URL. TRK_RETRY=1 (set by an adapter, Jira only):
#                         curl also gets `-D <file under TRK_TMP>` (the response headers only), and an HTTP 429 is
#                         called again after Retry-After seconds (absent or not a whole number: 5), at most 3 calls
#                         in all; a Retry-After above 30 → `ERROR 429 rate limited — Retry-After <n> s` at once,
#                         return 1. Without TRK_RETRY the curl argv is as before
#   api_pages <path[?query]>  GET page after page (per_page=&page=) until a short page, concatenated into one JSON
#                         array; stops at REGENT_TRACKER_MAX items with a WARN on stderr
#   api_merged <path[?query]> <jq filter>  GET page after page of merged MRs/PRs, newest first; the filter (with
#                         $p = branch_prefix) prints `branch <TAB> merged-at` lines; stops at MERGED_MAX (50) lines, a
#                         short page or REGENT_TRACKER_MAX items looked at; prints the lines newest merge first, one per
#                         branch, at most 50
#   uri <text>            the text URL-encoded (jq @uri)
#   status_state <+label…>  the state the last added runner label calls for: working (+regent-working), review
#                         (+regent-spec-review, +regent-review), parked (+regent-needs-human, +regent-failed); empty: none
#   status_value <todo|working|review|parked>  the status.<state> value; empty and `off` print nothing (off)
#   status_pick <options JSON> <value>  `id <TAB> label` of the first candidate of <value> (a comma list; each an id
#                         or a name, case-insensitive, surrounding spaces trimmed — the value's order, not the
#                         tracker's) among the options ({id, names, label}); nothing when none matches
#   status_move <key> <labels…>  after a label change: the state, its value, the options, the pick, the move; no state
#                         or off → no call; no match → `WARN status.<state>: none of '<value>' is <where> — labels only`
#                         on stderr, return 0 (the labels are the runner's state; the status only shows it to people)
#   status_report <options JSON> <todo: use|ignored> <against>  the doctor's lines `<state> <TAB> ok|off|none|ignored
#                         <TAB> <label or value> <TAB> <against>` — todo only when status.todo is set
#   JQ_DEFS               jq definitions: oneline (tabs and newlines → space), esc (one line: \ → \\, newline → \n,
#                         tab → \t), epoch (ISO 8601 with fractions or an offset → epoch seconds), native (an array of
#                         an issue's native values → the list's native column: the strings, a comma, tab or newline
#                         → space, trimmed, empty ones left out, joined by commas)
#   log_tail              stdin → its last 200 lines without CR, ANSI colour codes and GitLab's section markers
#                         (a CI job log)
# Environment: REGENT_TRACKER_TOKEN — the token (all trackers); REGENT_TRELLO_KEY — the Trello API key;
#   REGENT_TRACKER_PAGE_SIZE — items per page (default 100, tests use 2); REGENT_TRACKER_MAX — the paging cap
#   (default 500); REGENT_AUTOPILOT_ENV — the secrets file (config.sh).
# Exit codes of an adapter: 0 ok · 1 API error · 2 usage, config or a missing token.

TRK_HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$TRK_HERE/config.sh"

PAGE_SIZE=${REGENT_TRACKER_PAGE_SIZE:-100}
TRK_MAX=${REGENT_TRACKER_MAX:-500}

JQ_DEFS='
def oneline: gsub("[\t\r\n]"; " ");
def native: map(select(type == "string") | gsub("[,\t\r\n]"; " ") | gsub("^ +| +$"; "") | select(. != "")) | join(",");
def esc: gsub("\\\\"; "\\\\") | gsub("\r"; "") | gsub("\n"; "\\n") | gsub("\t"; "\\t");
def epoch: sub("\\.[0-9]+"; "")
  | if test("Z$") then fromdateiso8601
    else capture("^(?<d>.*)(?<s>[+-])(?<h>[0-9]{2}):?(?<m>[0-9]{2})$")
      | ((.d + "Z") | fromdateiso8601)
        - (if .s == "+" then 1 else -1 end) * ((.h | tonumber) * 3600 + (.m | tonumber) * 60)
    end;
'

trk_usage() {
  cat >&2 <<EOF
Usage: $(basename "$0") <verb> [args]
  list                    key <TAB> author <TAB> labels(comma) <TAB> created(ISO) <TAB> title <TAB> updated(ISO)
                          <TAB> native(comma) — the tracker's own values type.* and priority also match (Jira: the
                          issue type and the priority; GitHub: the issue type; GitLab: issue_type; Trello: empty);
                          never labels
  labeled <label>         key <TAB> author of the open issues carrying <label>
  show <key>              title, blank line, body
  state <key>             open | closed of the issue; none when it does not exist
  comments <key> <since>  author <TAB> created <TAB> body (one line, \\n escaped) — newer than <since> (ISO 8601)
  label <key> +a -b …     add / remove labels (creates a missing label)
  comment <key> <file>    post the file as a comment; prints its created time
  mr-open <key>           number of open MRs/PRs whose source branch starts with branch_prefix (an archive MR — branch
                          ending in -archive, title starting `docs: archive ` — not counted)
  mr-create <branch> <base> <title> <description-file> [--draft]
                          open the MR/PR of <branch> into <base>, or update the title and description of the open
                          one; prints number <TAB> url (nothing on a tracker without MRs: Trello, Jira)
  mr-ready <branch>       mark the open draft MR/PR of <branch> ready; prints number <TAB> url (nothing when none)
  create <title> <body-file> <labels>
                          open a new issue (labels: a comma list, may be empty); prints its key
  whoami                  the login of the token's user
  base-protected <branch> yes | no | unknown — whether the token's user is kept from pushing to <branch> directly
                          (unknown: the token may not read the protection; Trello, Jira: always unknown)
  mr-status <branch>      state(open|merged|closed|none) <TAB> ci(success|failed|running|none) <TAB>
                          mergeable(yes|no|unknown) <TAB> url — the newest MR/PR of <branch>
  mr-comments <branch> <since>
                          id <TAB> author <TAB> created <TAB> path:line (or -) <TAB> body (one line, \\n escaped) —
                          the unresolved review comments of the open MR/PR of <branch>, newer than <since>
  mr-reply <branch> <id> <file>
                          post the file as a reply in the thread of review comment <id>; prints its created time
  ci-log <branch>         the failing jobs of the open MR/PR's head: their names, one per line, then per job a
                          line `--- <name> ---` and the last 200 lines of its log
  mr-merged               branch <TAB> merged-at of the merged MRs/PRs whose source branch starts with
                          branch_prefix, newest merge first, at most 50 (Trello, Jira: nothing)
  mr-body <branch>        the description of the newest MR/PR of <branch> in any state; nothing when there is none
                          (Trello, Jira: nothing)
  issue-types             Jira only: the issue type names tracker.project offers for create (doctor)
  status-check            per status key (todo when set, working, review, parked) state <TAB> ok|off|none|ignored
                          <TAB> the name or the value <TAB> what it was checked against (doctor; GitHub: nothing
                          without github.project)
EOF
  exit 2
}
die_usage() { echo "ERROR $*" >&2; exit 2; }

# the labels whose addition moves the task's status — select.sh's L_* constants (a test keeps them equal)
TRK_L_WORKING=regent-working
TRK_L_SPEC=regent-spec-review
TRK_L_REVIEW=regent-review
TRK_L_NEEDS=regent-needs-human
TRK_L_FAILED=regent-failed

status_state() {
  local a v=""
  for a in "$@"; do
    case "$a" in
      "+$TRK_L_WORKING") v=working ;;
      "+$TRK_L_SPEC"|"+$TRK_L_REVIEW") v=review ;;
      "+$TRK_L_NEEDS"|"+$TRK_L_FAILED") v=parked ;;
    esac
  done
  printf '%s' "$v"
}

status_value() {
  local v
  case "$1" in
    todo) v=${CFG_STATUS_TODO:-} ;;
    working) v=${CFG_STATUS_WORKING:-} ;;
    review) v=${CFG_STATUS_REVIEW:-} ;;
    parked) v=${CFG_STATUS_PARKED:-} ;;
  esac
  [ "$v" = off ] || printf '%s' "$v"
}

status_pick() {
  printf '%s' "$1" | jq -r --arg v "$2" '
    def t: gsub("^\\s+|\\s+$"; "");
    . as $os
    | [($v | split(",") | map(t) | map(select(. != "")))[] as $c
       | $os[]? | select((.id | tostring) == $c
                         or ([.names[]? | select(. != null) | t | ascii_downcase] | index($c | ascii_downcase)))][0]
    | if . == null then empty else [(.id | tostring), (.label // "")] | join("\t") end'
}

status_move() {
  local key=$1 state value opts pick
  shift
  state=$(status_state "$@")
  [ -n "$state" ] || return 0
  value=$(status_value "$state")
  [ -n "$value" ] || return 0
  opts=$(tracker_status_options "$key") || exit 1
  pick=$(status_pick "$opts" "$value")
  if [ -z "$pick" ]; then
    echo "WARN status.$state: none of '$value' is $(tracker_status_where "$key") — labels only" >&2
    return 0
  fi
  pick=${pick%%$'\t'*}
  [ "$pick" = - ] && return 0
  tracker_status_apply "$key" "$pick" || exit 1
}

status_report() {
  local k value r
  for k in todo working review parked; do
    value=$(status_value "$k")
    if [ "$k" = todo ]; then
      [ -n "$value" ] || continue
      [ "$2" != ignored ] || { printf 'todo\tignored\t%s\t%s\n' "$value" "$3"; continue; }
    fi
    [ -n "$value" ] || { printf '%s\toff\t\t%s\n' "$k" "$3"; continue; }
    r=$(status_pick "$1" "$value")
    if [ -n "$r" ]; then printf '%s\tok\t%s\t%s\n' "$k" "${r#*$'\t'}" "$3"
    else printf '%s\tnone\t%s\t%s\n' "$k" "$value" "$3"; fi
  done
}

# the text with the secrets replaced by ***
mask() {
  local s=$1
  [ -n "${REGENT_TRACKER_TOKEN:-}" ] && s=${s//"$REGENT_TRACKER_TOKEN"/***}
  [ -n "${REGENT_TRELLO_KEY:-}" ] && s=${s//"$REGENT_TRELLO_KEY"/***}
  [ -n "${TRK_MASK:-}" ] && s=${s//"$TRK_MASK"/***}
  printf '%s' "$s"
}

# a curl config value: double quotes, \ and " escaped
cq() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }

uri() { jq -rn --arg s "$1" '$s | @uri'; }

log_tail() {
  local esc
  esc=$(printf '\033')
  tr -d '\r' | sed -e "s/${esc}\[[0-9;]*[A-Za-z]//g" -e 's/section_start:[0-9]*:[A-Za-z0-9_.-]*//g' \
    -e 's/section_end:[0-9]*:[A-Za-z0-9_.-]*//g' | tail -n 200
}

# _retry_after <header file>: the seconds of the last Retry-After header; absent or not a whole number → 5
_retry_after() {
  local v
  v=$(tr -d '\r' < "$1" | awk 'tolower($1) == "retry-after:" { v = $2 } END { print v }')
  case "$v" in ''|*[!0123456789]*) v=5 ;; esac
  printf '%s' "$v"
}

api() {
  local method=$1 path=$2 data=${3:-} body err status rc h msg hdr="" n=0 wait
  body=$(mktemp "$TRK_TMP/body.XXXXXX") && err=$(mktemp "$TRK_TMP/err.XXXXXX") || return 1
  set -- --fail-with-body --silent --show-error --max-time 30 -X "$method" -o "$body" -w '%{http_code}' --config -
  [ -n "$data" ] && set -- "$@" -H 'Content-Type: application/json' --data-binary "@$data"
  [ -n "${API_FOLLOW:-}" ] && set -- "$@" -L
  if [ "${TRK_RETRY:-}" = 1 ]; then hdr=$(mktemp "$TRK_TMP/head.XXXXXX") || return 1; set -- "$@" -D "$hdr"; fi
  while :; do
    n=$((n + 1))
    status=$( {
        printf 'url = %s\n' "$(cq "$(tracker_url "$path")")"
        tracker_headers | while IFS= read -r h; do printf 'header = %s\n' "$(cq "$h")"; done
      } | curl "$@" 2>"$err")
    rc=$?
    case "$status" in [0-9][0-9][0-9]) ;; *) status=000 ;; esac
    # TRK_RETRY: a 429 waits its Retry-After and calls again — at most 3 calls; a long wait is the next tick's
    [ -n "$hdr" ] && [ "$status" = 429 ] && [ "$n" -lt 3 ] || break
    wait=$(_retry_after "$hdr")
    if [ "${#wait}" -gt 4 ] || [ "$wait" -gt 30 ]; then echo "ERROR 429 rate limited — Retry-After $wait s" >&2; return 1; fi
    sleep "$wait"
  done
  if [ "$status" -ge 400 ]; then
    case " ${API_ALLOW:-} " in *" $status "*) cat "$body"; return 4 ;; esac
  fi
  if [ "$status" -ge 400 ] || [ "$status" = 000 ] || { [ "$rc" -ne 0 ] && [ "$rc" -ne 22 ]; }; then
    if [ -s "$body" ]; then msg=$(head -c 200 "$body"); else msg=$(head -c 200 "$err"); fi
    msg=$(printf '%s' "$msg" | tr '\t\r\n' '   ')
    echo "ERROR $status $(mask "$msg")" >&2
    return 1
  fi
  cat "$body"
}

api_pages() {
  local path=$1 page=1 n total=0 acc out sep='&'
  case "$path" in *\?*) ;; *) sep='?' ;; esac
  acc=$(mktemp "$TRK_TMP/pages.XXXXXX") || return 1
  printf '[]' > "$acc"
  while :; do
    out=$(api GET "$path${sep}per_page=$PAGE_SIZE&page=$page") || return 1
    n=$(printf '%s' "$out" | jq 'if type == "array" then length else error("not an array") end' 2>/dev/null) \
      || { echo "ERROR 200 not a JSON array: $(printf '%s' "$out" | head -c 200 | tr '\t\r\n' '   ')" >&2; return 1; }
    printf '%s' "$out" | jq -s '.[0] + .[1]' "$acc" - > "$acc.tmp" && mv "$acc.tmp" "$acc"
    total=$((total + n))
    [ "$n" -lt "$PAGE_SIZE" ] && break
    if [ "$total" -ge "$TRK_MAX" ]; then
      echo "WARN more than $TRK_MAX items at ${path%%\?*} — stopped at $TRK_MAX" >&2
      break
    fi
    page=$((page + 1))
  done
  cat "$acc"
}

MERGED_MAX=50

api_merged() {
  local path=$1 filter=$2 page=1 n total=0 out acc sep='&'
  case "$path" in *\?*) ;; *) sep='?' ;; esac
  acc=$(mktemp "$TRK_TMP/merged.XXXXXX") || return 1
  while :; do
    out=$(api GET "$path${sep}per_page=$PAGE_SIZE&page=$page") || return 1
    n=$(printf '%s' "$out" | jq 'if type == "array" then length else error("not an array") end' 2>/dev/null) \
      || { echo "ERROR 200 not a JSON array: $(printf '%s' "$out" | head -c 200 | tr '\t\r\n' '   ')" >&2; return 1; }
    printf '%s' "$out" | jq -r --arg p "$CFG_BRANCH_PREFIX" "$filter" >> "$acc" || return 1
    total=$((total + n))
    [ "$(awk 'END { print NR }' "$acc")" -ge "$MERGED_MAX" ] && break
    [ "$n" -lt "$PAGE_SIZE" ] && break
    [ "$total" -ge "$TRK_MAX" ] && break
    page=$((page + 1))
  done
  LC_ALL=C sort -t "$(printf '\t')" -k2,2r "$acc" | awk -F '\t' 'NF >= 2 && !seen[$1]++' | head -n "$MERGED_MAX"
}

# the arguments of a verb, checked; then the verb
tracker_main() {
  local verb=${1:-} key
  [ -n "$verb" ] || trk_usage
  shift
  case "$verb" in
    list)     [ $# -eq 0 ] || trk_usage ;;
    show|state|mr-open) [ $# -eq 1 ] || trk_usage ;;
    labeled)  [ $# -eq 1 ] || trk_usage
              case "$1" in ''|*,*) die_usage "'$1' is not a label name" ;; esac ;;
    comments) [ $# -eq 2 ] || trk_usage
              jq -en --arg s "$2" "$JQ_DEFS"' $s | epoch | numbers' >/dev/null 2>&1 || die_usage "'$2' is not an ISO 8601 time" ;;
    label)    [ $# -ge 2 ] || trk_usage
              for key in "${@:2}"; do
                case "$key" in [+-]?*) ;; *) die_usage "'$key': a label is +name or -name" ;; esac
                case "$key" in *,*) die_usage "'$key': a label name has no comma" ;; esac
              done ;;
    comment)  [ $# -eq 2 ] || trk_usage
              [ -f "$2" ] || die_usage "no file $2" ;;
    mr-create) [ $# -eq 4 ] || { [ $# -eq 5 ] && [ "$5" = --draft ]; } || trk_usage
              branch_ok "$2" || die_usage "'$2' is not a branch name"
              [ -f "$4" ] || die_usage "no file $4" ;;
    create)   [ $# -eq 3 ] || trk_usage
              [ -n "$1" ] || die_usage "an empty title"
              [ -f "$2" ] || die_usage "no file $2"
              case "$1$3" in *$'\t'*|*$'\n'*) die_usage "a tab or a newline in the title or the labels" ;; esac ;;
    mr-ready|base-protected|mr-status|ci-log|mr-body) [ $# -eq 1 ] || trk_usage ;;
    mr-comments) [ $# -eq 2 ] || trk_usage
              jq -en --arg s "$2" "$JQ_DEFS"' $s | epoch | numbers' >/dev/null 2>&1 || die_usage "'$2' is not an ISO 8601 time" ;;
    mr-reply) [ $# -eq 3 ] || trk_usage
              case "$2" in ''|*[!A-Za-z0-9_-]*) die_usage "'$2' is not a comment id" ;; esac
              case "$2" in review-*|comment-*) case "${2#*-}" in ''|*[!0-9]*) die_usage "'$2' is not a comment id" ;; esac ;; esac
              [ -f "$3" ] || die_usage "no file $3" ;;
    whoami|mr-merged) [ $# -eq 0 ] || trk_usage ;;
    issue-types) [ $# -eq 0 ] && declare -F verb_issue_types >/dev/null || trk_usage ;;
    status-check) [ $# -eq 0 ] && declare -F verb_status_check >/dev/null || trk_usage ;;
    -h|--help|help) trk_usage ;;
    *) trk_usage ;;
  esac
  case "$verb" in
    mr-create|mr-ready|base-protected|mr-status|mr-comments|mr-reply|ci-log|mr-body)
              branch_ok "$1" || die_usage "'$1' is not a branch name" ;;
    create|labeled) ;;
    *) [ $# -ge 1 ] && { tracker_key_ok "$1" || die_usage "'$1' is not a valid key"; } ;;
  esac

  command -v jq >/dev/null 2>&1 || die_usage "jq not on PATH"
  command -v curl >/dev/null 2>&1 || die_usage "curl not on PATH"
  config_load >&2 || exit 2
  config_load_env
  [ -n "${REGENT_TRACKER_TOKEN:-}" ] || die_usage "REGENT_TRACKER_TOKEN not set (env file or environment)"
  [ -n "$CFG_TRACKER_PROJECT" ] || die_usage "tracker.project is empty in $CONFIG_FILE"
  tracker_check_config
  case "$verb" in
    mr-create|mr-ready|mr-status|mr-comments|mr-reply|ci-log|mr-body)
      case "$1" in "$CFG_BRANCH_PREFIX"?*) ;; *) die_usage "'$1' does not start with branch_prefix '$CFG_BRANCH_PREFIX'" ;; esac ;;
  esac

  TRK_TMP=$(mktemp -d "${TMPDIR:-/tmp}/regent-tracker.XXXXXX") || exit 1
  trap 'rm -rf "$TRK_TMP"' EXIT
  case "$verb" in
    mr-open) verb_mr_open "$@" ;;
    mr-create) verb_mr_create "$@" ;;
    mr-ready) verb_mr_ready "$@" ;;
    base-protected) verb_base_protected "$@" ;;
    mr-status) verb_mr_status "$@" ;;
    mr-comments) verb_mr_comments "$@" ;;
    mr-reply) verb_mr_reply "$@" ;;
    ci-log) verb_ci_log "$@" ;;
    mr-merged) verb_mr_merged ;;
    mr-body) verb_mr_body "$@" ;;
    issue-types) verb_issue_types ;;
    status-check) verb_status_check ;;
    *) "verb_$verb" "$@" ;;
  esac
}

# a git branch name the MR verbs accept: letters, digits, . _ / -; no leading dash, no "..", no trailing / or .lock
branch_ok() {
  case "$1" in ''|-*|*..*|*[!A-Za-z0-9._/-]*|*/|*.lock) return 1 ;; esac
  return 0
}
