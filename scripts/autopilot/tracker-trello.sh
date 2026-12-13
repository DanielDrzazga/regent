#!/usr/bin/env bash
# tracker-trello.sh — the autopilot tracker adapter for Trello cards (REST v1, https://api.trello.com/1).
#
# One interface for all trackers (docs/autopilot.md → Tracker adapters). Reads ai/autopilot.conf of the current
# directory: tracker.project = the board id (or the board's short link from its URL), label (the opt-in board
# label, by name), status.todo / .working / .review / .parked (the lists a card is created in and moves to). A key is
# the card's shortLink (the 8 characters in the card's URL); the author is the username of the card's creator (its
# createCard action); created is the time encoded in the card id.
#
# Usage (in the project root):  bash ${CLAUDE_PLUGIN_ROOT}/scripts/autopilot/tracker-trello.sh <verb> [args]
#   list                    open cards with the label, every page:
#                           key <TAB> author <TAB> labels(comma) <TAB> created(ISO) <TAB> title <TAB> updated(ISO)
#                           <TAB> native — always empty: a card has no native type or priority (labels only)
#                           (updated: the card's dateLastActivity)
#   labeled <label>         open cards carrying <label>: key <TAB> author
#   show <key>              the card name, blank line, the description
#   state <key>             closed for an archived card (GET /cards/{id}?fields=closed), else open; none when it does
#                           not exist (400, 404)
#   comments <key> <since>  author <TAB> created <TAB> text (one line, \n escaped) of the comments newer than <since>
#   label <key> +a -b …     add / remove card labels; a missing label is created on the board first. Then
#                           tracker-lib's status_move: when an added runner label calls for a state whose status.<state>
#                           is not off, GET /boards/{board}/lists?filter=open&fields=id,name, the first candidate that is
#                           an open list, and — unless the card is in it already — PUT /cards/{key} {idList, pos: "top"};
#                           none on the board → the WARN, exit 0 (labels only)
#   comment <key> <file>    post the file as a comment; prints its created time
#   mr-open <key>           0 — Trello has no merge requests (no API call)
#   mr-create <branch> <base> <title> <file> [--draft], mr-ready <branch>
#                           nothing (no API call): the runner names the pushed branch in a comment
#   create <title> <file> <labels>
#                           POST /cards in the first open list status.todo names (candidates as in label; empty: the
#                           board's first open list — GET /boards/{board}/lists?filter=open&fields=id,name; set and
#                           none open → ERROR, exit 1), the file as desc, then the labels; prints the new card's shortLink
#   whoami                  GET /members/me?fields=username → username
#   base-protected <branch> unknown (no API call): the git host's protection is not Trello's
#   mr-status <branch>      `none none unknown -` (no API call); mr-comments, mr-reply, ci-log, mr-merged, mr-body:
#                           nothing (no API call — no archive after merge on Trello, no MR description to verify)
#   status-check            doctor: one GET /boards/{board}/lists?filter=open&fields=id,name, then tracker-lib's
#                           status_report against the board's open lists
# No Done list: Trello has no merge request whose merge would call for one.
# Environment: REGENT_TRELLO_KEY — the API key; REGENT_TRACKER_TOKEN — the token (both sent as the key and token
#   query parameters, on curl's stdin); REGENT_TRACKER_PAGE_SIZE, REGENT_TRACKER_MAX — paging
#   (scripts/autopilot/tracker-lib.sh).
# Exit codes: 0 ok · 1 API error (`ERROR <status> <text>` on stderr) · 2 usage, config or a missing key or token.

set -u
umask 077
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/tracker-lib.sh"

TRELLO_API=https://api.trello.com/1

tracker_url() {
  local sep='?'
  case "$1" in *\?*) sep='&' ;; esac
  printf '%s%s%skey=%s&token=%s' "$TRELLO_API" "$1" "$sep" "$(uri "$REGENT_TRELLO_KEY")" "$(uri "$REGENT_TRACKER_TOKEN")"
}
tracker_headers() { printf '%s\n' "Accept: application/json" "User-Agent: regent-autopilot"; }
tracker_key_ok() { case "$1" in ''|*[!A-Za-z0-9]*) return 1 ;; esac; }
tracker_check_config() {
  [ -n "${REGENT_TRELLO_KEY:-}" ] || die_usage "REGENT_TRELLO_KEY not set (env file or environment)"
  case "$CFG_TRACKER_PROJECT" in
    *[!A-Za-z0-9]*) die_usage "tracker.project '$CFG_TRACKER_PROJECT' is not a Trello board id" ;;
  esac
  BOARD="/boards/$CFG_TRACKER_PROJECT"
}

# the card id's first 8 hex digits are its creation time
TRELLO_DEFS='
def hex2dec: ascii_downcase | explode | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end));
def created: .id[0:8] | hex2dec | todate;
'

# _cards <label>: the open cards carrying <label>, every page, sorted by id — one JSON array of
# {key, author, labels, created, title, updated}
_cards() {
  local acc out n total=0 before="" path
  acc=$(mktemp "$TRK_TMP/cards.XXXXXX"); printf '[]' > "$acc"
  while :; do
    path="$BOARD/cards?fields=name,shortLink,labels,closed,dateLastActivity&actions=createCard&action_memberCreator_fields=username&limit=$PAGE_SIZE"
    [ -n "$before" ] && path="$path&before=$before"
    out=$(api GET "$path") || return 1
    n=$(printf '%s' "$out" | jq 'if type == "array" then length else error("not an array") end' 2>/dev/null) \
      || { echo "ERROR 200 not a JSON array: $(printf '%s' "$out" | head -c 200 | tr '\t\r\n' '   ')" >&2; return 1; }
    printf '%s' "$out" | jq -s '.[0] + .[1]' "$acc" - > "$acc.tmp" && mv "$acc.tmp" "$acc"
    total=$((total + n))
    [ "$n" -lt "$PAGE_SIZE" ] && break
    if [ "$total" -ge "$TRK_MAX" ]; then
      echo "WARN more than $TRK_MAX cards on board $CFG_TRACKER_PROJECT — stopped at $TRK_MAX" >&2
      break
    fi
    before=$(printf '%s' "$out" | jq -r '[.[].id] | min')
  done
  jq --arg label "$1" "$JQ_DEFS$TRELLO_DEFS"'
    [unique_by(.id) | sort_by(.id) | .[] | select(.closed | not) | select([.labels[].name] | index($label))
     | {key: .shortLink,
        author: ([.actions[]? | select(.type == "createCard") | .memberCreator.username][0] // ""),
        labels: ([.labels[].name] | join(",")), created: created, title: (.name | oneline),
        updated: (.dateLastActivity // created)}]' "$acc"
}

verb_list() {
  local cards
  cards=$(_cards "$CFG_LABEL") || exit 1
  printf '%s' "$cards" | jq -r '.[] | [.key, .author, .labels, .created, .title, .updated, ""] | join("\t")'
}

verb_labeled() {
  local cards
  cards=$(_cards "$1") || exit 1
  printf '%s' "$cards" | jq -r '.[] | [.key, .author] | join("\t")'
}

verb_show() {
  local card
  card=$(api GET "/cards/$1?fields=name,desc") || exit 1
  printf '%s' "$card" | jq -r '.name, "", (.desc // "")'
}

verb_state() {
  local card rc
  card=$(API_ALLOW="400 404" api GET "/cards/$1?fields=closed"); rc=$?
  case "$rc" in
    0) printf '%s' "$card" | jq -r 'if .closed == true then "closed" else "open" end' ;;
    4) echo none ;;
    *) exit 1 ;;
  esac
}

verb_comments() {
  local items
  items=$(api GET "/cards/$1/actions?filter=commentCard&since=$(uri "$2")&limit=1000") || exit 1
  [ "$(printf '%s' "$items" | jq 'length')" -ge 1000 ] && echo "WARN 1000 comments on card $1 — older ones left out" >&2
  printf '%s' "$items" | jq -r --arg since "$2" "$JQ_DEFS"'
    ($since | epoch) as $s | sort_by(.date) | .[] | select((.date | epoch) > $s)
    | [.memberCreator.username, .date, ((.data.text // "") | esc)] | join("\t")'
}

# the status hooks of tracker-lib's status_move: the board's open lists; the move (none when the card is there)
_lists() { api GET "$BOARD/lists?filter=open&fields=id,name"; }
_list_options() { jq -c '[.[]? | {id, names: [.name], label: .name}]'; }
tracker_status_options() { local l; l=$(_lists) || return 1; printf '%s' "$l" | _list_options; }
tracker_status_where() { printf 'an open list of board %s' "$CFG_TRACKER_PROJECT"; }
tracker_status_apply() {
  local json
  [ "$2" != "${TRELLO_CARD_LIST:-}" ] || return 0
  json=$(mktemp "$TRK_TMP/move.XXXXXX")
  jq -n --arg l "$2" '{idList: $l, pos: "top"}' > "$json"
  api PUT "/cards/$1" "$json" >/dev/null
}

verb_label() {
  local key=$1 a name id labels card json
  shift
  labels=$(api GET "$BOARD/labels?fields=name,color&limit=1000") || exit 1
  card=$(api GET "/cards/$key?fields=idLabels,idList") || exit 1
  for a in "$@"; do
    name=${a#?}
    id=$(printf '%s' "$labels" | jq -r --arg n "$name" '[.[] | select(.name == $n) | .id][0] // ""')
    case "$a" in
      +*)
        if [ -z "$id" ]; then
          json=$(mktemp "$TRK_TMP/label.XXXXXX")
          jq -n --arg n "$name" '{name: $n, color: "purple"}' > "$json"
          id=$(api POST "$BOARD/labels" "$json") || exit 1
          id=$(printf '%s' "$id" | jq -r '.id // ""')
          [ -n "$id" ] || { echo "ERROR 200 the created label has no id" >&2; exit 1; }
        fi
        if ! printf '%s' "$card" | jq -e --arg id "$id" '.idLabels | index($id)' >/dev/null; then
          json=$(mktemp "$TRK_TMP/add.XXXXXX")
          jq -n --arg id "$id" '{value: $id}' > "$json"
          api POST "/cards/$key/idLabels" "$json" >/dev/null || exit 1
        fi ;;
      -*)
        [ -n "$id" ] || continue
        printf '%s' "$card" | jq -e --arg id "$id" '.idLabels | index($id)' >/dev/null || continue
        api DELETE "/cards/$key/idLabels/$id" >/dev/null || exit 1 ;;
    esac
  done
  TRELLO_CARD_LIST=$(printf '%s' "$card" | jq -r '.idList // ""')
  status_move "$key" "$@"
}

# the doctor's check of the status keys against the board's open lists (one call)
verb_status_check() {
  local l
  l=$(_lists) || exit 1
  status_report "$(printf '%s' "$l" | _list_options)" use "$(tracker_status_where)"
}

verb_comment() {
  local json out
  json=$(mktemp "$TRK_TMP/comment.XXXXXX")
  jq -Rs '{text: .}' "$2" > "$json" || exit 1
  out=$(api POST "/cards/$1/actions/comments" "$json") || exit 1
  printf '%s' "$out" | jq -r '.date'
}

verb_mr_open() { echo 0; }
# no merge requests on Trello: the runner pushes the branch and names it in a comment
verb_mr_create() { :; }
verb_mr_ready() { :; }

# a new card in the list status.todo names, else the board's first open list; its labels through verb_label
verb_create() {
  local lists list json out key a labels=$3 todo
  lists=$(_lists) || exit 1
  todo=$(status_value todo)
  if [ -n "$todo" ]; then
    list=$(status_pick "$(printf '%s' "$lists" | _list_options)" "$todo"); list=${list%%$'\t'*}
    [ -n "$list" ] || { echo "ERROR 200 status.todo: none of '$todo' is an open list of board $CFG_TRACKER_PROJECT" >&2; exit 1; }
  else
    list=$(printf '%s' "$lists" | jq -r '.[0].id // ""')
    [ -n "$list" ] || { echo "ERROR 200 board $CFG_TRACKER_PROJECT has no open list" >&2; exit 1; }
  fi
  json=$(mktemp "$TRK_TMP/card.XXXXXX")
  jq -Rs --arg t "$1" --arg l "$list" '{idList: $l, name: $t, desc: .}' "$2" > "$json" || exit 1
  out=$(api POST /cards "$json") || exit 1
  key=$(printf '%s' "$out" | jq -r '.shortLink // ""')
  [ -n "$key" ] || { echo "ERROR 200 the created card has no shortLink" >&2; exit 1; }
  if [ -n "$labels" ]; then
    set -- "$key"
    local IFS=,
    for a in $labels; do [ -z "$a" ] || set -- "$@" "+$a"; done
    unset IFS
    [ $# -lt 2 ] || ( verb_label "$@" ) || exit 1
  fi
  printf '%s\n' "$key"
}

verb_whoami() {
  local me
  me=$(api GET "/members/me?fields=username") || exit 1
  printf '%s' "$me" | jq -r 'if type == "object" then .username // empty else empty end'
}
# the git host is not Trello: its branch protection cannot be read here (no API call)
verb_base_protected() { echo unknown; }
# nor its merge requests, review comments and pipelines (no API call): no rework candidates on Trello
verb_mr_status() { printf 'none\tnone\tunknown\t-\n'; }
verb_mr_comments() { :; }
verb_mr_reply() { :; }
verb_ci_log() { :; }
verb_mr_merged() { :; }
verb_mr_body() { :; }

tracker_main "$@"
