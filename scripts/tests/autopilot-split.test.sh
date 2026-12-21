#!/usr/bin/env bash
# Tests for autopilot's split of an issue above its size ceiling (docs/autopilot.md#large-issues): the SPLIT PROPOSAL
# parser, split = propose (the parking comment, nothing pushed, `/regent approve-split` creates the children once),
# split = auto (the children at once), split = off (the ordinary park), the child chain's Blocked by lines and labels,
# the parent's regent-epic and checklist, an unreadable section, a size within the ceiling, a create that fails
# half-way (no duplicate child on the retry), a foreign author's command, shadow mode, a child admitted on a second host
# (the bot author, the marker line, the epic parent) and the bot-written issues that stay foreign.
# A stateful fake `curl` first on PATH serves a GitLab tracker from a JSON state file; a fake `claude` writes the Draft;
# a local bare repo is origin. No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-split.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
QUEUE_SH="$HERE/../autopilot/queue.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-split-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-split.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC LC_ALL=C
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"
TAB=$(printf '\t')

# ------------------------------------------------------------------ fake tracker (curl)
# State: {clock, failcreate (the POST /issues number that fails, 0: none), creates, issues: [{key, title, body, author,
# labels, created, state}], comments: [{key, author, created, body}], mrs: []}. Log: `CALL <method> <url>`.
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
tick_clock() { upd '.clock += 1'; jq -r '1794830400 + .clock | todate' "$S"; }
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
elif [ "$method" = GET ] && [[ $path =~ ^$GL/labels/ ]]; then body='{"name":"x"}'
elif [ "$method" = GET ] && [[ $path =~ ^$GL/labels$ ]]; then body='[]'   # no status label (status.*: labels only)
elif [ "$method" = PUT ] && [[ $path =~ ^$GL/issues/([0-9]+)$ ]]; then
  t=$(tick_clock)
  upd --arg k "${BASH_REMATCH[1]}" --arg t "$t" --slurpfile d "$data" '
    ($d[0].add_labels // "" | split(",") | map(select(. != ""))) as $a | ($d[0].remove_labels // "" | split(",")) as $r
    | (.issues[] | select(.key == $k)) |= (.labels = ((.labels + $a | unique) - $r) | .updated = $t)'
  body='{}'
elif [ "$method" = POST ] && [[ $path =~ ^$GL/issues/([0-9]+)/notes$ ]]; then
  k=${BASH_REMATCH[1]}; t=$(tick_clock)
  upd --arg k "$k" --arg t "$t" --slurpfile d "$data" '.comments += [{key: $k, author: "bot", created: $t, body: $d[0].body}]
        | (.issues[] | select(.key == $k) | .updated) = $t'
  status=201; body=$(jq -n --arg t "$t" '{created_at: $t}')
elif [ "$method" = POST ] && [[ $path =~ ^$GL/issues$ ]]; then
  upd '.creates += 1'
  if [ "$(jq '.creates == .failcreate' "$S")" = true ]; then status=500; body='{"message":"boom"}'
  else
    t=$(tick_clock)
    upd --arg t "$t" --slurpfile d "$data" '.issues += [{key: ([.issues[].key | tonumber] | max + 1 | tostring), author: "bot",
          labels: ($d[0].labels // "" | split(",") | map(select(. != ""))), created: $t, title: $d[0].title,
          body: $d[0].description, state: "open"}]'
    status=201; body=$(jq '.issues[-1] | {iid: (.key | tonumber)}' "$S")
  fi
elif [ "$method" = GET ] && [ "$path" = https://git.example.com/api/v4/user ]; then body='{"id":1,"username":"bot"}'
elif [ "$method" = GET ] && [[ $path =~ ^$GL/merge_requests$ ]]; then body='[]'
elif [ "$method" = POST ] && [[ $path =~ ^$GL/merge_requests$ ]]; then body='{"iid":1,"web_url":"https://git.example.com/acme/app/-/merge_requests/1"}'
else
  status=404; body='{"message":"Not Found"}'; echo "UNMATCHED $method $url" >> "$FAKE_LOG"
fi
printf '%s' "$body" > "$out"
[ -n "$w" ] && printf '%s' "$status"
[ "$status" -ge 400 ] && exit 22
exit 0
EOF
chmod +x "$T/bin/curl"

# ------------------------------------------------------------------ fake claude
# `/regent:propose <change>`: a Draft with Size $FAKE_SIZE (default L), committed, and the final message of
# $FAKE_SCENARIO (a file; default: NEEDS HUMAN with a three-child SPLIT PROPOSAL)
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
echo "ARGS $*" >> "$FAKE_T/claude.calls"
C=$(printf '%s' "$2" | awk '{ print $1 }' | sed 's#^/regent:propose ##'); C=$(printf '%s' "$2" | awk '{ print $2 }')
d="ai/changes/$C"; mkdir -p "$d/specs"
printf '# Proposal: %s\n\n| Field | Value |\n|-------|-------|\n| Status | Draft |\n' "$C" > "$d/proposal.md"
printf '# Tasks: %s\n\n- [ ] T-01: [BE] a — REQ-001/AC-1\n\n---\nTotal: 12 tasks | Size: %s\n' "$C" "${FAKE_SIZE:-L}" > "$d/tasks.md"
git add -f "$d/proposal.md" "$d/tasks.md" >/dev/null; git commit -q -m "docs: draft $C" >/dev/null
TEXT='Draft written: ai/changes/'"$C"'/ — Size L, above max_size S.

## NEEDS HUMAN
1. Split the change as below? — recommended: yes (each part fits S); alternative: raise max_size

## SPLIT PROPOSAL
### 1. **Tags on notes**
Add and remove tags on a note; list notes by tag.
### 2. Search notes
- Case-insensitive search over title and body.
- Uses the tag filter of part 1.
### 3. Archive notes
Archive and unarchive; the list leaves archived notes out.

AUTOPILOT: NEEDS HUMAN'
[ -n "${FAKE_SCENARIO:-}" ] && [ -f "$FAKE_SCENARIO" ] && TEXT=$(cat "$FAKE_SCENARIO")
echo '{"type":"system","subtype":"init"}'
jq -cn --arg t "$TEXT" '{type: "result", subtype: "success", is_error: false, total_cost_usd: 1.5, session_id: "s",
  result: $t, errors: [], permission_denials: []}'
EOF
chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"; SC=""; FSIZE=""
  : > "$LOG"; rm -f "$T/claude.calls"
  printf '{"clock":0,"failcreate":0,"creates":0,"issues":[],"comments":[],"mrs":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/ai/docs"; echo "# Architecture" > "$P/ai/docs/architecture.md"; echo demo > "$P/README.md"
  git -C "$P" add -f README.md ai/docs/architecture.md; git -C "$P" commit -q -m init; git -C "$P" push -q origin master 2>/dev/null
  set -- "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = acme/app" "$@"
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "autonomy = mr" "max_size = S" "schedule.window = 00:00-00:00" "allowed_authors = alice" \
      "budget.five_hour_usd = 100" "budget.per_task_usd = 50" "triage = off" "sync_base = off" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/ai/autopilot.conf"
  PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
  mkdir -p "$H"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
  jqs '.issues += [{key: "7", author: "alice", labels: ["regent", "bug", "priority:high"], created: "2026-11-10T10:00:00Z",
        title: "Notes: tags, search, archive", body: "A big request", state: "open"}]'
}
SN=0
jqs() { jq "$@" "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; }
labels_of() { jq -r --arg k "$1" '.issues[] | select(.key == $k) | .labels | sort | join(",")' "$STATE"; }
body_of() { jq -r --arg k "$1" '.issues[] | select(.key == $k) | .body' "$STATE"; }
title_of() { jq -r --arg k "$1" '.issues[] | select(.key == $k) | .title' "$STATE"; }
comments_of() { jq -r --arg k "$1" '.comments[] | select(.key == $k) | .body' "$STATE"; }
nissues() { jq '.issues | length' "$STATE"; }
scenario() { SC="$S/sc-$1.txt"; printf '%s\n' "$2" > "$SC"; }
# say <author> <text>: a comment on issue 7
say() { jqs --arg a "$1" --arg b "$2" '.clock += 1 | .comments += [{key: "7", author: $a, created: (1794830400 + .clock | todate), body: $b}]
          | (.issues[] | select(.key == "7") | .updated) = (1794830400 + .clock | todate)'; }
# window <HH:MM-HH:MM>: schedule.window (13:00-14:00 leaves NOW outside: the commands run, then exit 11)
window() { sed -i.bak "s/^schedule.window = .*/schedule.window = $1/" "$P/ai/autopilot.conf"; }

tick() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_SIZE="${FSIZE:-L}" \
    FAKE_STATE="$STATE" FAKE_LOG="$LOG" FAKE_SCENARIO="$SC" FAKE_T="$T" "$@" "$BASH" "$AP" tick 2>&1)
  code=$?
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
W="7-notes-tags-search-archive"
pushed() { git -C "$S/origin.git" show-ref -q --verify "refs/heads/regent/$W"; }

# parse <text>: split_parse of a final message
parse() { out=$(printf '%s\n' "$1" | "$BASH" -c 'TAB=$(printf "\t"); . "$1"; split_parse; echo "rc=$? why=$SPLIT_WHY"' _ "$QUEUE_SH"); }

# ================================================================== the parser
name="parse: three children — titles without the markup, 1-3 scope lines (a leading - removed), tab separated"
parse '## NEEDS HUMAN
1. Split? — recommended: yes

## SPLIT PROPOSAL
### 1. **Tags**
Add tags.
### 2) Search
- Search title and body.
- Case-insensitive.

### 3. Archive
Archive notes.
Unarchive them.
List leaves them out.

AUTOPILOT: NEEDS HUMAN'
expect_eq "$(printf '%s\n' "$out" | sed -n 1p)" "1${TAB}Tags${TAB}Add tags."
expect_eq "$(printf '%s\n' "$out" | sed -n 2p)" "2${TAB}Search${TAB}Search title and body.${TAB}Case-insensitive."
expect_eq "$(printf '%s\n' "$out" | sed -n 3p | cut -f1,2,5)" "3${TAB}Archive${TAB}List leaves them out."
expect_has "rc=0"
name="jira (E17): _ref writes the key, _unref reads it back from the marker line; #12 or a lower-case key is no Jira key"
out=$(CFG_TRACKER=jira "$BASH" -c '. "$1"; . "$2"
  line="Created by Regent autopilot from the split proposal of $(_ref PROJ-12) (larger than max_size)."
  ref=$(printf "%s\n" "$line" | sed -n "s/^Created by Regent autopilot from the split proposal of \([^ ]*\).*$/\1/p")
  printf "%s|%s|%s|%s\n" "$(_ref PROJ-12)" "$(_unref "$ref")" "$(_unref "#12")" "$(_unref proj-12)"' _ "$HERE/../autopilot/config.sh" "$QUEUE_SH" 2>&1)
expect_eq "$out" "PROJ-12|PROJ-12||"

name="parse: a section in a code fence, a heading with text after SPLIT PROPOSAL, ended by another ## heading"
parse '## SPLIT PROPOSAL (2 parts)
```
### 1. A
a
### 2. B
b
```
## Notes
### 3. not a child'
expect_eq "$(printf '%s\n' "$out" | grep -c '^[0-9]')" 2
name="parse: unreadable — one child, seven, out of order, no scope, four scope lines, no section"
parse '## SPLIT PROPOSAL
### 1. Only
x'
expect_has "rc=1 why=1 children (2-6 expected)"
parse "## SPLIT PROPOSAL$(for i in 1 2 3 4 5 6 7; do printf '\n### %s. C%s\nscope' "$i" "$i"; done)"
expect_has "why=7 children"
parse '## SPLIT PROPOSAL
### 2. B
b
### 1. A
a'
expect_has "why=child 2 is not number 1 in order"
parse '## SPLIT PROPOSAL
### 1. A
### 2. B
b'
expect_has "why=child 1 has no scope line"
parse '## SPLIT PROPOSAL
### 1. A
a
b
c
d
### 2. B
b'
expect_has "why=child 1 has 4 scope lines"
parse 'nothing here'
expect_has "why=no ## SPLIT PROPOSAL section"

# ================================================================== split = propose (default)
name="propose: the Draft above max_size parks with the proposal and the approve-split hint; nothing pushed"
fresh
tick
expect_code 3
expect_has "OUTCOME needs-human propose"
expect_has "INFO split proposal: 3 children (size L > max_size S, split = propose)"
expect_has "INFO not pushed: a split proposal waits"
pushed && bad "the oversized Draft was pushed" || ok
comments_of 7 | grep -q '^Regent autopilot: needs a person (`propose`, branch `regent/'"$W"'`, not pushed) — the change is larger' && ok || bad "comment: $(comments_of 7)"
comments_of 7 | grep -qF 'Comment `/regent approve-split`' && ok || bad "no approve-split hint"
comments_of 7 | grep -qF '### 2. Search notes' && ok || bad "the proposal is not in the comment"
expect_eq "$(labels_of 7)" "bug,priority:high,regent,regent-needs-human,regent-why:split"
expect_eq "$(awk 'END { print NR }' "$PD/wt/$W/.autopilot/split.tsv")" 3
expect_eq "$(nissues)" 1

name="approve-split by a foreign author: ignored, no reply, no issue"
say mallory "/regent approve-split"
window 13:00-14:00
tick
expect_code 11
expect_eq "$(nissues)" 1
comments_of 7 | grep -q 'approve-split` (mallory)' && bad "replied to a foreign author" || ok

name="approve-split by an allowed author: three children in order, each blocked by the one before"
say alice "/regent approve-split"
tick
expect_code 11
expect_has "INFO command /regent approve-split on 7 by alice"
expect_eq "$(nissues)" 4
expect_eq "$(title_of 8),$(title_of 9),$(title_of 10)" "Tags on notes,Search notes,Archive notes"
body_of 8 | grep -q '^Blocked by' && bad "the first child is blocked" || ok
body_of 9 | grep -qx 'Blocked by: #8' && ok || bad "child 2 body: $(body_of 9)"
body_of 10 | grep -qx 'Blocked by: #9' && ok || bad "child 3 body: $(body_of 10)"
body_of 9 | grep -qx 'Case-insensitive search over title and body.' && ok || bad "child 2 scope: $(body_of 9)"
body_of 8 | grep -qF 'Part 1 of 3 of #7 — Notes: tags, search, archive.' && ok || bad "the link to the parent: $(body_of 8)"
name="… the children carry the opt-in label and the parent's type label (not its priority, not the runner's)"
expect_eq "$(labels_of 8)" "bug,regent"
expect_eq "$(labels_of 10)" "bug,regent"
name="… the parent: regent-epic, no regent-needs-human, a checklist comment, a reply; the Draft's branch deleted"
expect_eq "$(labels_of 7)" "bug,priority:high,regent,regent-epic"
comments_of 7 | grep -qF -- '- [ ] #9 — Search notes (blocked by #8)' && ok || bad "checklist: $(comments_of 7)"
comments_of 7 | grep -q '^Regent autopilot: `/regent approve-split` (alice) — split into #8, #9, #10' && ok || bad "reply: $(comments_of 7)"
[ -e "$PD/wt/$W" ] && bad "the worktree stays" || ok
git -C "$P" show-ref -q --verify "refs/heads/regent/$W" && bad "the local branch stays" || ok
pushed && bad "pushed" || ok
name="… a second approve-split: a reply, no new issue"
say alice "/regent approve-split"
tick
expect_eq "$(nissues)" 4
comments_of 7 | tail -n 1 | grep -qF 'nothing to split' && ok || bad "reply: $(comments_of 7 | tail -n 1)"
name="… the next tick in the window: the epic is skipped, child 1 runs, children 2 and 3 wait"
window 00:00-00:00
FSIZE=S; scenario done 'Draft.
AUTOPILOT: NEEDS HUMAN'
tick
expect_has "SKIP 7 regent-epic (split into child issues)"
expect_has "SKIP 9 blocked by 8"
expect_has "SKIP 10 blocked by 9"
expect_has "PICK 8 propose"

# ================================================================== split = auto
name="auto: the children at once, the parent an epic, no needs-human; the tick ends 0 with outcome split"
fresh "split = auto"
jqs '(.issues[0].labels) += ["regent-spec"]'
tick
expect_code 0
expect_has "outcome=split"
expect_eq "$(nissues)" 4
expect_eq "$(labels_of 7)" "bug,priority:high,regent,regent-epic,regent-spec"
expect_eq "$(labels_of 9)" "bug,regent,regent-spec"
body_of 9 | grep -qx 'Blocked by: #8' && ok || bad "child 2 body: $(body_of 9)"
comments_of 7 | grep -q 'needs a person' && bad "a needs-human comment in auto mode" || ok
comments_of 7 | grep -q '^Regent autopilot: split into 3 issues (split = auto)' && ok || bad "checklist: $(comments_of 7)"
pushed && bad "pushed" || ok
[ -e "$PD/wt/$W" ] && bad "the worktree stays" || ok

name="auto: a create that fails half-way parks the issue; approve-split then creates only the missing children"
fresh "split = auto"
jqs '.failcreate = 2'
tick
expect_code 3
expect_has "WARN the split of 7 stopped"
expect_eq "$(nissues)" 2
expect_eq "$(labels_of 7)" "bug,priority:high,regent,regent-needs-human,regent-why:split"
comments_of 7 | grep -qF '/regent approve-split' && ok || bad "comment: $(comments_of 7)"
say alice "/regent approve-split"
window 13:00-14:00
tick
expect_eq "$(nissues)" 4
expect_eq "$(jq -r '[.issues[] | .title] | map(select(. == "Tags on notes")) | length' "$STATE")" 1
body_of 9 | grep -qx 'Blocked by: #8' && ok || bad "child 2 (created on the retry) body: $(body_of 9)"
expect_eq "$(labels_of 7)" "bug,priority:high,regent,regent-epic"

# ================================================================== split = off, not split
name="off: the ordinary park — the branch pushed, no split file, no issue created"
fresh "split = off"
tick
expect_code 3
expect_not "split proposal"
pushed && ok || bad "the branch was not pushed (ordinary park)"
comments_of 7 | grep -q 'approve-split' && bad "a split hint with split = off" || ok
expect_eq "$(nissues)" 1

name="an unreadable SPLIT PROPOSAL: the ordinary park, with a note why"
fresh
scenario one '## NEEDS HUMAN
1. Split? — recommended: yes

## SPLIT PROPOSAL
### 1. Everything
all of it

AUTOPILOT: NEEDS HUMAN'
tick
expect_code 3
pushed && ok || bad "not pushed"
[ -e "$PD/wt/$W/.autopilot/split.tsv" ] && bad "a split file" || ok
comments_of 7 | grep -qF 'the split proposal could not be read (1 children (2-6 expected))' && ok || bad "comment: $(comments_of 7)"

name="a SPLIT PROPOSAL of a Draft within max_size: the ordinary park"
fresh "max_size = L"
tick
expect_code 3
[ -e "$PD/wt/$W/.autopilot/split.tsv" ] && bad "a split file" || ok
pushed && ok || bad "not pushed"

name="approve-split on an issue that is not parked: nothing to split"
fresh
tick
jqs '(.issues[0].labels) -= ["regent-needs-human"]'
say alice "/regent approve-split"
window 13:00-14:00
tick
expect_eq "$(nissues)" 1
comments_of 7 | tail -n 1 | grep -qF 'nothing to split: the issue is not parked with a split proposal' && ok || bad "reply: $(comments_of 7 | tail -n 1)"

# ================================================================== children on every host
# second_host: host B — its own clone of origin with the same config and its own autopilot home (no split.children)
second_host() {
  P2="$S/projB"; H2="$S/aphomeB"
  git clone -q "$S/origin.git" "$P2" 2>/dev/null
  mkdir -p "$P2/ai"; cp "$P/ai/autopilot.conf" "$P2/ai/autopilot.conf"
  PD2="$H2/projB-$(cd "$P2" && pwd | cksum | cut -d' ' -f1)"
}
tickB() {
  out=$(cd "$P2" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H2" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostB \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_SIZE="${FSIZE:-L}" \
    FAKE_STATE="$STATE" FAKE_LOG="$LOG" FAKE_SCENARIO="$SC" FAKE_T="$T" "$@" "$BASH" "$AP" tick 2>&1)
  code=$?
}
user_calls() { grep -c '^CALL GET https://git.example.com/api/v4/user$' "$LOG" | tr -d ' '; }

name="a child created on host A is admitted on host B: the bot author (whoami), the marker line, an epic parent of an allowed author"
fresh
tick
say alice "/regent approve-split"
window 13:00-14:00
tick
expect_eq "$(nissues)" 4
second_host
window 00:00-00:00; cp "$P/ai/autopilot.conf" "$P2/ai/autopilot.conf"
FSIZE=S; scenario done 'Draft.
AUTOPILOT: NEEDS HUMAN'
: > "$LOG"
tickB
expect_has "SKIP 7 regent-epic (split into child issues)"
expect_has "PICK 8 propose"
expect_has "SKIP 9 blocked by 8"
expect_has "SKIP 10 blocked by 9"
expect_has "foreign=0"
expect_eq "$(user_calls)" 1
expect_eq "$(cut -f1,2 "$PD2/split.children" 2>/dev/null | tr '\t\n' ':,')" "8:7,9:7,10:7,"
expect_eq "$(cut -d' ' -f2 "$PD2/whoami" 2>/dev/null)" bot
name="… the next tick: the admitted keys and whoami come from the cache (no whoami, no show of a child)"
: > "$LOG"
tickB
expect_has "foreign=0"
expect_eq "$(user_calls)" 0
expect_eq "$(grep -c '^CALL GET https://git.example.com/api/v4/projects/acme%2Fapp/issues/10$' "$LOG" | tr -d ' ')" 0
expect_eq "$(wc -l < "$PD2/split.children" | tr -d ' ')" 3

name="a bot-written issue with the marker but a parent without regent-epic, and the report issue, stay foreign"
fresh "max_size = L"
jqs '.issues += [{key: "20", author: "bot", labels: ["regent"], created: "2026-11-11T10:00:00Z", title: "Part",
        body: "Scope.\n\nCreated by Regent autopilot from the split proposal of #7 (larger than max_size).", state: "open"},
      {key: "21", author: "bot", labels: ["regent"], created: "2026-11-11T11:00:00Z", title: "Regent autopilot report",
        body: "Regent autopilot posts its report here as a comment after each window.", state: "open"},
      {key: "22", author: "mallory", labels: ["regent"], created: "2026-11-11T12:00:00Z", title: "Mine",
        body: "Created by Regent autopilot from the split proposal of #7 (larger than max_size).", state: "open"}]'
FSIZE=S; scenario done 'Draft.
AUTOPILOT: NEEDS HUMAN'
tick
expect_has "PICK 7 propose"
expect_has "foreign=3"
[ -e "$PD/split.children" ] && bad "a foreign issue admitted: $(cat "$PD/split.children")" || ok
expect_not "PICK 20"; expect_not "PICK 21"; expect_not "PICK 22"
name="… with the parent an epic, the bot's child is admitted (and only it)"
jqs '(.issues[] | select(.key == "7") | .labels) += ["regent-epic"]'
tick
expect_has "SKIP 7 regent-epic (split into child issues)"
expect_has "foreign=2"
expect_eq "$(cut -f1 "$PD/split.children" 2>/dev/null)" 20

# ================================================================== shadow mode
name="shadow: an epic is skipped; the commands (approve-split) are not read; nothing is written"
fresh "mode = shadow"
jqs '(.issues[0].labels) += ["regent-epic"]'
say alice "/regent approve-split"
: > "$LOG"
tick
expect_has "SKIP 7 regent-epic (split into child issues)"
expect_has "INFO commands skipped (shadow mode)"
grep -q 'CALL \(PUT\|POST\)' "$LOG" && bad "a tracker write in shadow mode" || ok

echo "autopilot-split.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
