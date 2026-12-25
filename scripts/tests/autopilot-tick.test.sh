#!/usr/bin/env bash
# Tests for `autopilot.sh tick` (scripts/autopilot/select.sh): the queue, the choice, the claim, the step and the
# tracker side of each outcome. A stateful fake `curl` first on PATH serves a GitHub and a GitLab tracker from a JSON
# state file; a local bare repo is origin (its post-receive hook records push options and opens a GitLab MR on
# `merge_request.create`, as GitLab does); a fake `claude` writes the artifacts a session would and ends with the
# `AUTOPILOT:` line. No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-tick.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-tick-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-tick.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"
TAB=$(printf '\t')

# ------------------------------------------------------------------ fake tracker (curl)
# State $FAKE_STATE: {clock, issues: [{key, title, body, author, labels, created, state, native}], comments: [{key, author,
# created, body}], mrs: [{num, source, target, title, body, draft, state}]}. Log $FAKE_LOG: `CALL <method> <url>`,
# request bodies in $FAKE_LOG.data.<n>.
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
if [ -n "$data" ]; then n=$(grep -c '^DATA ' "$FAKE_LOG"); cp "$data" "$FAKE_LOG.data.$n"; echo "DATA $n" >> "$FAKE_LOG"; else data=/dev/null; fi
path=${url%%\?*}; query=""; case "$url" in *\?*) query=${url#*\?} ;; esac
qp() { printf '&%s&' "$query" | sed -n "s/.*&$1=\([^&]*\)&.*/\1/p" | sed -e 's/%2F/\//g' -e 's/%3A/:/g'; }
page=$(qp page); [ -n "$page" ] || page=1
upd() { jq "$@" "$S" > "$S.tmp" && mv "$S.tmp" "$S"; }
tick_clock() { upd '.clock += 1'; jq -r '1794830400 + .clock | todate' "$S"; }
status=200; body=""
GH='https://api\.github\.com/repos/acme/app'
GL='https://git\.example\.com/api/v4/projects/acme%2Fapp'
if [ -n "${FAKE_STOP_FAIL:-}" ] && [[ $url == *labels=regent-stop* ]]; then
  status=502; body='{"message":"Bad Gateway"}'
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | select(.state == "open") | {number: (.key | tonumber), state, title, body, user: {login: .author},
              created_at: .created, labels: [.labels[] | {name: .}]} + (if .native then {type: {id: 1, name: .native}} else {} end)]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues/([0-9]+)$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '.issues[] | select(.key == $k) | {number: (.key | tonumber), title, body}' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^$GH/issues/([0-9]+)/comments$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {user: {login: .author}, created_at: .created, body}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^($GH|$GL)/labels/ ]]; then body='{"name":"x"}'
elif [ "$method" = GET ] && [[ $path =~ ^$GL/labels$ ]]; then body='[]'   # no status label (status.*: labels only)
elif [ "$method" = POST ] && [[ $path =~ ^($GH|$GL)/labels$ ]]; then status=201; body='{}'
elif [ "$method" = POST ] && [[ $path =~ ^$GH/issues/([0-9]+)/labels$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --slurpfile d "$data" '(.issues[] | select(.key == $k) | .labels) |= (. + $d[0].labels | unique)'
  body='[]'
elif [ "$method" = DELETE ] && [[ $path =~ ^$GH/issues/([0-9]+)/labels/(.+)$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --arg l "${BASH_REMATCH[2]//%3A/:}" '(.issues[] | select(.key == $k) | .labels) |= map(select(. != $l))'
  body='[]'
elif [ "$method" = POST ] && [[ $path =~ ^$GH/issues/([0-9]+)/comments$ ]]; then
  k=${BASH_REMATCH[1]}; t=$(tick_clock)
  upd --arg k "$k" --arg t "$t" --slurpfile d "$data" '.comments += [{key: $k, author: "bot", created: $t, body: $d[0].body}]'
  status=201; body=$(jq -n --arg t "$t" '{created_at: $t}')
elif [ "$method" = GET ] && [[ $path =~ ^$GH/pulls$ ]]; then
  head=$(qp head); head=${head#*:}
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg h "$head" '[.mrs[] | select(.state == "open") | select($h == "" or .source == $h)
          | {number: .num, head: {ref: .source}, base: {ref: .target}, title, body, draft, node_id: "PR_\(.num)",
             html_url: "https://github.com/acme/app/pull/\(.num)"}]' "$S"); fi
elif [ "$method" = POST ] && [[ $path =~ ^$GH/pulls$ ]]; then
  upd --slurpfile d "$data" '.mrs += [{num: (.mrs | length + 1), source: $d[0].head, target: $d[0].base, title: $d[0].title,
        body: $d[0].body, draft: ($d[0].draft // false), state: "open"}]'
  status=201; body=$(jq '.mrs[-1] | {number: .num, html_url: "https://github.com/acme/app/pull/\(.num)"}' "$S")
elif [ "$method" = PATCH ] && [[ $path =~ ^$GH/pulls/([0-9]+)$ ]]; then
  n=${BASH_REMATCH[1]}
  upd --argjson n "$n" --slurpfile d "$data" '(.mrs[] | select(.num == $n)) |= (. + {title: $d[0].title, body: $d[0].body, target: $d[0].base})'
  body=$(jq -n --argjson n "$n" '{number: $n, html_url: "https://github.com/acme/app/pull/\($n)"}')
elif [ "$method" = POST ] && [ "$url" = https://api.github.com/graphql ]; then
  n=$(jq -r '.variables.id | sub("PR_"; "")' "$data")
  upd --argjson n "$n" '(.mrs[] | select(.num == $n) | .draft) = false'
  body='{"data":{"markPullRequestReadyForReview":{"pullRequest":{"number":1}}}}'
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | select(.state == "open") | {iid: (.key | tonumber), state: "opened", title, description: .body,
              author: {username: .author}, created_at: .created, labels} + (if .native then {issue_type: .native} else {} end)]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '.issues[] | select(.key == $k) | {iid: (.key | tonumber), title, description: .body}' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)/notes$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {author: {username: .author}, created_at: .created, body, system: false}]' "$S"); fi
elif [ "$method" = PUT ] && [[ $path =~ ^$GL/issues/([0-9]+)$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --slurpfile d "$data" '
    ($d[0].add_labels // "" | split(",") | map(select(. != ""))) as $a | ($d[0].remove_labels // "" | split(",")) as $r
    | (.issues[] | select(.key == $k) | .labels) |= ((. + $a | unique) - $r)'
  body='{}'
elif [ "$method" = POST ] && [[ $path =~ ^$GL/issues/([0-9]+)/notes$ ]]; then
  k=${BASH_REMATCH[1]}; t=$(tick_clock)
  upd --arg k "$k" --arg t "$t" --slurpfile d "$data" '.comments += [{key: $k, author: "bot", created: $t, body: $d[0].body}]'
  status=201; body=$(jq -n --arg t "$t" '{created_at: $t}')
elif [ "$method" = GET ] && [[ $path =~ ^$GL/merge_requests$ ]]; then
  src=$(qp source_branch)
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg s "$src" '[.mrs[] | select(.state == "open") | select($s == "" or .source == $s)
          | {iid: .num, source_branch: .source, target_branch: .target, title, description: .body, draft,
             web_url: "https://git.example.com/acme/app/-/merge_requests/\(.num)"}]' "$S"); fi
elif [ "$method" = POST ] && [[ $path =~ ^$GL/merge_requests$ ]]; then
  upd --slurpfile d "$data" '.mrs += [{num: (.mrs | length + 1), source: $d[0].source_branch, target: $d[0].target_branch,
        title: $d[0].title, body: $d[0].description, draft: ($d[0].title | test("^Draft:")), state: "open"}]'
  status=201; body=$(jq '.mrs[-1] | {iid: .num, web_url: "https://git.example.com/acme/app/-/merge_requests/\(.num)"}' "$S")
elif [ "$method" = PUT ] && [[ $path =~ ^$GL/merge_requests/([0-9]+)$ ]]; then
  n=${BASH_REMATCH[1]}
  upd --argjson n "$n" --slurpfile d "$data" '(.mrs[] | select(.num == $n)) |= (. + ({title: $d[0].title, body: $d[0].description,
        target: $d[0].target_branch} | with_entries(select(.value != null)))) | (.mrs[] | select(.num == $n)) |= (.draft = (.title | test("^Draft:")))'
  body=$(jq -n --argjson n "$n" '{iid: $n, web_url: "https://git.example.com/acme/app/-/merge_requests/\($n)"}')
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
# lib.sh: mkchange <change> <Status> <done> <total>, verification <change> <PASS|FAIL> (both commit); in the SDD
# directory the runner exports to the session (REGENT_SDD_DIR), else ai
cat > "$T/lib.sh" <<'EOF'
mkchange() {
  local c=$1 st=$2 d=$3 n=$4 i box dir
  dir="${REGENT_SDD_DIR:-ai}/changes/$c"
  mkdir -p "$dir/specs" src
  printf '# Proposal: %s\n\n## Metadata\n\n| Field | Value |\n|-------|-------|\n| Type | feature |\n| Status | %s |\n\n## Solution\n\n### Summary\nA ping endpoint that answers pong.\n\n## Decisions and assumptions\n\n| Date | Type | Issue | Resolution |\n|------|------|-------|------------|\n| 2026-11-16 | ASSUMPTION (autopilot) | route name | /ping — rejected: /health (taken) |\n' "$c" "$st" > "$dir/proposal.md"
  printf '# Design: %s\n\n### Affected Files\n\n| Layer | Changes | Files |\n|-------|---------|-------|\n| Domain | demo | `src/a.ts` |\n' "$c" > "$dir/design.md"
  printf '# Spec: demo — Delta for %s\n\n## ADDED\n\n### REQ-001: Demo\n\n**Acceptance Criteria:**\n- [ ] AC-1: it works\n' "$c" > "$dir/specs/demo.md"
  { printf '# Tasks: %s\n\n## Implementation\n' "$c"
    i=1
    while [ "$i" -le "$n" ]; do
      box=' '; [ "$i" -le "$d" ] && box=x
      printf -- '- [%s] T-0%s: [BE] step %s — REQ-001/AC-1 — files: src/a.ts — verification: test REQ-001/AC-1\n' "$box" "$i" "$i"
      i=$((i + 1))
    done
    printf -- '\n---\nTotal: %s tasks | Size: M\n' "$n"; } > "$dir/tasks.md"
  [ -f src/a.ts ] || echo 'export const a = 1;' > src/a.ts
  git add -f "$dir/proposal.md" "$dir/design.md" "$dir/specs/demo.md" "$dir/tasks.md" src/a.ts >/dev/null
  git commit -q -m "docs: change $c $st $d/$n" >/dev/null
}
verification() {
  printf '# Verification: %s\n\nVerdict: %s\nDate: 2026-11-16\nCommit HEAD: %s\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 6 | Security Review | ✅ |\n\n## AC coverage (from Stage 2)\n| REQ/AC | Test | Status |\n|--------|------|--------|\n| REQ-001/AC-1 | ping.test.ts › pong | ✅ |\n' "$1" "$2" "$(git rev-parse HEAD)" > "${REGENT_SDD_DIR:-ai}/changes/$1/verification.md"
  git add -f "${REGENT_SDD_DIR:-ai}/changes/$1/verification.md" >/dev/null
  git commit -q -m "docs: verify $1" >/dev/null
}
# archive_change <change>: what /regent:archive does to the tree (archive = in-mr): the delta merged into
# <SDD dir>/specs/demo.md with a History row, the change moved to <SDD dir>/changes/archive/ (the caller commits)
archive_change() {
  local c=$1 d=${REGENT_SDD_DIR:-ai}
  mkdir -p "$d/specs" "$d/changes/archive"
  { if [ -f "$d/specs/demo.md" ]; then cat "$d/specs/demo.md"; else printf '# Spec: demo\n'; fi
    printf '\n'; sed -n '/^### REQ-/,$p' "$d/changes/$c/specs/demo.md"
    printf '\n## History\n\n| Date | Change | Type | Description |\n|------|--------|------|-------------|\n| 2026-11-16 | %s | feature | A ping endpoint. |\n' "$c"
  } > "$d/specs/demo.md.new" && mv "$d/specs/demo.md.new" "$d/specs/demo.md"
  git mv "$d/changes/$c" "$d/changes/archive/2026-11-16-$c"
  git add -f "$d/specs/demo.md"
}
EOF

# The fake claude follows the prompt like a session would: propose writes the change (Approved when
# REGENT_AUTOPILOT_AUTONOMY=mr, else Draft), apply checks off the open tasks (or the one of --tasks), verify writes a
# PASS. $FAKE_SCENARIO (a file), when set and present, replaces that behavior.
cat > "$T/bin/claude" <<EOF
#!/bin/bash
echo "ARGS \$*" >> "$T/claude.calls"
echo "ENV tracker=\${REGENT_TRACKER_TOKEN:-unset} autonomy=\${REGENT_AUTOPILOT_AUTONOMY:-unset} max_size=\${REGENT_AUTOPILOT_MAX_SIZE:-unset} sdd=\${REGENT_SDD_DIR:-unset}" >> "$T/claude.calls"
. "$T/lib.sh"
P2=\$2
C=\$(printf '%s' "\$P2" | awk '{ print \$2 }')
result() {
  jq -cn --arg s "\$1" --argjson c "\$2" --arg t "\$3" '{type: "result", subtype: \$s, is_error: (\$s != "success"),
    total_cost_usd: \$c, session_id: "sess", result: \$t, errors: [], permission_denials: []}'
}
echo '{"type":"system","subtype":"init"}'
# one tool call per session through the audit hook (E5), as Claude Code would run it
[ -z "\${REGENT_AUTOPILOT_AUDIT:-}" ] || printf '{"session_id":"s-%s","tool_name":"Bash","tool_input":{"command":"ls src"},"cwd":"%s"}' "\$\$" "\$PWD" \
  | bash "$HERE/../hooks/autopilot-audit.sh"
if [ -n "\${FAKE_SCENARIO:-}" ] && [ -f "\$FAKE_SCENARIO" ]; then . "\$FAKE_SCENARIO"; exit 0; fi
case "\$P2" in
  "/regent:propose "*)
    st=Draft; [ "\$REGENT_AUTOPILOT_AUTONOMY" = mr ] && st=Approved
    mkchange "\$C" "\$st" 0 2
    result success 0.5 "Proposal \$st.
AUTOPILOT: DONE" ;;
  "/regent:apply "*)
    t=\$(printf '%s' "\$P2" | sed -n 's/.*--tasks \([0-9]*\).*/\1/p')
    tf="\${REGENT_SDD_DIR:-ai}/changes/\$C/tasks.md"
    if [ -n "\$t" ]; then sed -i.bak "s/^- \[ \] T-0\$t:/- [x] T-0\$t:/" "\$tf"
    else sed -i.bak 's/^- \[ \] T-/- [x] T-/' "\$tf"; fi
    rm -f "\$tf.bak"
    echo "// \$t" >> src/a.ts
    git commit -qam "feat: tasks of \$C" >/dev/null
    result success 1.0 "Tasks done.
AUTOPILOT: DONE" ;;
  "/regent:verify "*)
    verification "\$C" PASS
    result success 0.8 "Verdict PASS.

## MR description

Adds GET /ping answering pong (the AC: it works → ping.test.ts).

AUTOPILOT: DONE" ;;
  "/regent:archive "*)
    archive_change "\$C"
    d=\${REGENT_SDD_DIR:-ai}
    git commit -q -m "chore: archive \$C" -- "\$d/specs/demo.md" "\$d/changes/\$C" "\$d/changes/archive/2026-11-16-\$C"
    result success 1.0 "## Archive: \$C

## Retrospective
NO FINDINGS

AUTOPILOT: DONE" ;;
  *) result success 0.001 "ok" ;;
esac
EOF
chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
# fresh <github|gitlab> [config lines…]: a new origin (push options on, the hook), project, autopilot home, state.
# FRESH_SD=<dir>: the project's SDD directory, set by a committed .claude/regent.conf
fresh() {
  local kind=$1 sd=${FRESH_SD:-ai}; shift
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"; PUSHLOG="$S/push.log"
  : > "$LOG"; : > "$PUSHLOG"; rm -f "$T/claude.calls"; SC=""
  printf '{"clock":0,"issues":[],"comments":[],"mrs":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  git -C "$S/origin.git" config receive.advertisePushOptions true
  cat > "$S/origin.git/hooks/post-receive" <<HOOK
#!/bin/bash
i=0; create=0; title=""; target=""
while [ "\$i" -lt "\${GIT_PUSH_OPTION_COUNT:-0}" ]; do
  eval "o=\\\$GIT_PUSH_OPTION_\$i"
  echo "PUSHOPT \$o" >> "$PUSHLOG"
  case "\$o" in merge_request.create) create=1 ;; merge_request.title=*) title=\${o#*=} ;; merge_request.target=*) target=\${o#*=} ;; esac
  i=\$((i + 1))
done
while read -r old new ref; do
  echo "PUSH \$ref" >> "$PUSHLOG"
  src=\${ref#refs/heads/}
  if [ "\$create" = 1 ] && [ "\$(jq --arg s "\$src" '[.mrs[] | select(.source == \$s and .state == "open")] | length' "$STATE")" = 0 ]; then
    jq --arg s "\$src" --arg t "\$title" --arg g "\$target" '.mrs += [{num: (.mrs | length + 1), source: \$s, target: \$g,
      title: \$t, body: "", draft: (\$t | test("^Draft:")), state: "open"}]' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
  fi
done
HOOK
  chmod +x "$S/origin.git/hooks/post-receive"
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/$sd/docs" "$P/src"; echo "# Architecture" > "$P/$sd/docs/architecture.md"; echo demo > "$P/README.md"
  # src/a.ts exists before any session: a propose session writes inside ai/changes/<change>/ only (step profiles)
  echo 'export const a = 1;' > "$P/src/a.ts"
  [ "$sd" = ai ] || { mkdir -p "$P/.claude"; printf 'dir=%s\n' "$sd" > "$P/.claude/regent.conf"; git -C "$P" add -f .claude/regent.conf; }
  git -C "$P" add -f README.md "$sd/docs/architecture.md" src/a.ts; git -C "$P" commit -q -m init; git -C "$P" push -q origin master 2>/dev/null
  if [ "$kind" = github ]; then set -- "tracker = github" "tracker.project = acme/app" "$@"
  else set -- "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = acme/app" "$@"; fi
  # the test's own lines override these defaults
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "schedule.window = 00:00-00:00" "allowed_authors = alice,Bob" "budget.five_hour_usd = 100" \
      "budget.per_task_usd = 20" "wip.max_open_mrs = 3" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/$sd/autopilot.conf"
  WTROOT="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)/wt"
  mkdir -p "$H"
  # a fresh snapshot: no probe, the ledger decides
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
}
SN=0
# issue <key> <author> <labels> <created> <title>
# issue <key> <author> <labels> <created> <title> [native]: native — GitHub's issue type name, GitLab's issue_type
issue() {
  jq --arg k "$1" --arg a "$2" --arg l "$3" --arg c "$4" --arg t "$5" --arg n "${6:-}" \
    '.issues += [{key: $k, author: $a, labels: ($l | split(",")), created: $c, title: $t, body: "Please \($t)", state: "open"}
                 + (if $n == "" then {} else {native: $n} end)]' \
    "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}
labels_of() { jq -r --arg k "$1" '.issues[] | select(.key == $k) | .labels | sort | join(",")' "$STATE"; }
comments_of() { jq -r --arg k "$1" '.comments[] | select(.key == $k) | .body' "$STATE"; }
# lastc <key>: the body of the newest comment of the issue (a park comment comes after the claim)
lastc() { jq -r --arg k "$1" '[.comments[] | select(.key == $k)] | last | .body' "$STATE"; }
ncomments() { jq --arg k "$1" '[.comments[] | select(.key == $k)] | length' "$STATE"; }
# person_label <key> +a -b …   person_comment <key> <author> <text>
person_label() {
  local k=$1 a; shift
  for a in "$@"; do
    case "$a" in
      +*) jq --arg k "$k" --arg l "${a#+}" '(.issues[] | select(.key == $k) | .labels) |= (. + [$l] | unique)' "$STATE" > "$STATE.tmp" ;;
      -*) jq --arg k "$k" --arg l "${a#-}" '(.issues[] | select(.key == $k) | .labels) |= map(select(. != $l))' "$STATE" > "$STATE.tmp" ;;
    esac
    mv "$STATE.tmp" "$STATE"
  done
}
person_comment() {
  jq --arg k "$1" --arg a "$2" --arg b "$3" '.clock += 1 | .comments += [{key: $k, author: $a, created: (1794830400 + .clock | todate), body: $b}]' \
    "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
}
scenario() { SC="$S/sc-$1.sh"; printf '%s\n' "$2" > "$SC"; }

# tick [env…]: autopilot.sh tick in the project
tick() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" \
    FAKE_SCENARIO="$SC" "$@" "$BASH" "$AP" tick 2>&1)
  code=$?
}
spend() { printf '%s\tproj\tX\tpropose\t%s\ts\n' "$NOW" "$1" >> "$H/ledger.tsv"; }
# inflight <change> <Status> <done> <total> [verification]: a worktree of this host with the change committed
inflight() {
  git -C "$P" worktree add -q -b "regent/$1" "$WTROOT/$1" master 2>/dev/null
  mkdir -p "$WTROOT/$1/.autopilot"; grep -qxF .autopilot/ "$P/.git/info/exclude" 2>/dev/null || echo .autopilot/ >> "$P/.git/info/exclude"
  (cd "$WTROOT/$1" && . "$T/lib.sh" && mkchange "$1" "$2" "$3" "$4" && { [ -z "${5:-}" ] || verification "$1" "$5"; })
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
expect_log()  { grep -qF -- "$1" "$LOG" && ok || bad "not in the curl log: $1"; }
writes() { grep -cE '^CALL (POST|PUT|PATCH|DELETE) ' "$LOG" | tr -d ' '; }
calls() { cat "$T/claude.calls" 2>/dev/null | grep -c '^ARGS' | tr -d ' '; }

# ================================================================== the queue and the choice
name="nothing runnable → exit 10 with the TICK line, appended to ticks.log"
fresh github
tick
expect_code 10
expect_has "INFO nothing runnable"
expect_has "TICK 10 phase=window picked=- step=- outcome=- spent=0.00 remaining=100.00 foreign=0"
grep -q "proj TICK 10 phase=window" "$H/ticks.log" && ok || bad "ticks.log line"

name="foreign author: skipped without a comment or a label, counted in the TICK line"
fresh github
issue 1 mallory regent 2026-11-10T10:00:00Z "Add ping"
issue 2 BOB bug 2026-11-10T10:00:00Z "Not opted in"
tick
expect_code 10; expect_has "foreign=1"
expect_eq "$(writes)" 0
expect_eq "$(labels_of 1)" regent

name="order: priority first, then the oldest; PICK printed"
fresh github "autonomy = spec"
issue 1 alice regent 2026-11-09T10:00:00Z "Old without priority"
issue 2 bob regent,priority:high 2026-11-11T10:00:00Z "Newer high"
issue 3 alice regent,priority:high 2026-11-10T10:00:00Z "Older high"
issue 4 alice regent,priority:low 2026-11-08T10:00:00Z "Oldest low"
tick
expect_code 0
expect_has "PICK 3 propose est=4.00 remaining=100.00"
expect_has "OUTCOME advanced propose"

name="claim: +regent-working, the started-on comment, the issue text into .autopilot/issue.md"
expect_eq "$(labels_of 3)" "priority:high,regent,regent-working"
comments_of 3 | head -n 1 | grep -qx 'Regent autopilot: started on hostA, branch regent/3-older-high' && ok || bad "claim comment: $(comments_of 3)"
grep -q 'Please Older high' "$WTROOT/3-older-high/.autopilot/issue.md" && ok || bad "issue.md"
grep -q 'ENV tracker=unset autonomy=spec max_size=M' "$T/claude.calls" && ok || bad "claude saw the tracker token"

name="advanced: one comment line with the step, the cost and the tasks; nothing else"
comments_of 3 | tail -n 1 | grep -qx 'propose done · ≈ \$0.50 · 0/2 · hostA' && ok || bad "advanced comment: $(comments_of 3 | tail -n 1)"
expect_has "TICK 0 phase=window picked=3 step=propose outcome=advanced spent=0.50"

name="in flight first: the change in this host's worktree beats the new issues"
tick
expect_code 0
expect_has "PICK 3 spec-review est=0.00"

name="spec-review: push, a draft PR titled Draft: <title> with the summary and the assumptions, labels"
expect_has "OUTCOME spec-review spec-review"
expect_eq "$(labels_of 3)" "priority:high,regent,regent-spec-review"
awk -F '\t' '$1 == "approve" && $2 == "3" && $5 == "the Draft proposal is ready for review" { f = 1 } END { exit !f }' "$H"/proj-*/human.tsv && ok || bad "no approve row right after the spec-review park: $(cat "$H"/proj-*/human.tsv 2>&1)"
expect_eq "$(jq -r '.mrs[0] | "\(.title)|\(.draft)|\(.source)|\(.target)"' "$STATE")" "Draft: Older high|true|regent/3-older-high|master"
jq -r '.mrs[0].body' "$STATE" | grep -q 'A ping endpoint that answers pong' && ok || bad "summary not in the PR"
jq -r '.mrs[0].body' "$STATE" | grep -q '\*\*route name\*\* — /ping — rejected: /health' && ok || bad "assumption not in the PR"
git -C "$S/origin.git" show-ref -q --verify refs/heads/regent/3-older-high && ok || bad "branch not pushed"
comments_of 3 | tail -n 1 | grep -q 'https://github.com/acme/app/pull/1' && ok || bad "spec-review comment"

name="spec-review waits for regent-approved: the next issue is taken meanwhile"
tick
expect_has "SKIP 3 regent-spec-review (waiting for regent-approved)"
expect_has "PICK 2 propose"

name="approved: approve (labels back to working), then apply"
person_label 3 +regent-approved
rm -f "$T/claude.calls"
tick
expect_code 0
expect_has "PICK 3 approve est=0.00"
expect_has "OUTCOME advanced approve"
expect_eq "$(labels_of 3)" "priority:high,regent,regent-working"
expect_eq "$(git -C "$WTROOT/3-older-high" log -1 --format=%s)" "docs: approve 3-older-high"
expect_eq "$(calls)" 0
tick
expect_has "PICK 3 apply est=3.00"
expect_has "OUTCOME advanced apply"
comments_of 3 | tail -n 1 | grep -qx 'apply done · ≈ \$1.00 · 2/2 · hostA' && ok || bad "apply comment: $(comments_of 3 | tail -n 1)"

name="wip: open MRs at wip.max_open_mrs block a new issue"
fresh github "wip.max_open_mrs = 1"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
jq '.mrs += [{num: 9, source: "regent/9-x", target: "master", title: "x", body: "", draft: false, state: "open"}]' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
tick
expect_code 10
expect_has "SKIP 1 wip: 1 open MRs (wip.max_open_mrs = 1)"
expect_eq "$(writes)" 0

name="limits: \$0 left → exit 12 before any tracker write"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
spend 100
tick
expect_code 12
expect_has "SKIP 1 propose est=4.00 × 1.3 > remaining=0.00"
expect_has "INFO limits: budget-5h"
expect_eq "$(writes)" 0
expect_eq "$(calls)" 0

name="a small budget goes to the verify of a change in flight, not to a new propose"
fresh github
issue 1 alice regent,priority:high 2026-11-09T10:00:00Z "New one"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 2 2
spend 95.5
tick
expect_code 0
expect_has "PICK 2 verify est=3.00 remaining=4.50"
expect_has "OUTCOME advanced verify"
name="… and a new propose that does not fit is skipped with exit 12"
fresh github
issue 1 alice regent 2026-11-09T10:00:00Z "New one"
spend 95.5
tick
expect_code 12
expect_has "SKIP 1 propose est=4.00 × 1.3 > remaining=4.50"

name="apply that does not fit shrinks to the next task (--tasks)"
fresh github
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 4
spend 95.5
tick
expect_code 0
expect_has "PICK 2 apply est=1.50 remaining=4.50 tasks=2"
grep -q -- '-p /regent:apply 2-in-flight --tasks 2 ' "$T/claude.calls" && ok || bad "apply --tasks: $(cat "$T/claude.calls")"

name="estimates: the median of ≥ 3 usage.sh runs of that command and size"
fresh github
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Sized"
mkdir -p "$P/ai/changes/archive/2026-01-01-old"
printf 'Total: 2 tasks | Size: S\n' > "$P/ai/changes/archive/2026-01-01-old/tasks.md"
for r in 1:1.00 2:3.00 3:2.50; do
  printf 'R\tr%s\told\t/regent:propose\t1.5.0\ts\t0\t1\t1\t1\n' "${r%%:*}"
  printf 'M\tr%s\topus\tmedium\tmain\t1\t1\t0\t0\t0\t1\t%s\n' "${r%%:*}" "${r#*:}"
done > "$S/usage.tsv"
tick
expect_has "PICK 1 propose est=2.50"

name="claim lost: an earlier started-on comment of another host → exit 10, labels kept, no session, no worktree"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
person_comment 1 bot "Regent autopilot: started on hostB, branch regent/1-add-ping"
tick
expect_code 10
expect_has "INFO claim lost: 1 was started on hostB first"
expect_eq "$(labels_of 1)" "regent,regent-working"
expect_eq "$(calls)" 0
[ -e "$WTROOT/1-add-ping" ] && bad "worktree left behind" || ok
name="… while a release by the other host lets this host win"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
person_comment 1 bot "Regent autopilot: started on hostB, branch regent/1-add-ping"
person_comment 1 bot "Regent autopilot: delivered on hostB, branch regent/1-add-ping — x"
tick
expect_code 0; expect_has "INFO claimed 1 on hostA"

name="issue with regent-working but no worktree here: another host's"
fresh github
issue 1 alice regent,regent-working 2026-11-10T10:00:00Z "Add ping"
tick
expect_code 10; expect_has "SKIP 1 regent-working without a worktree here"

# ================================================================== outcomes
name="needs-human: push, the report as a comment, labels -working +needs-human"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario nh 'result success 0.3 "Challenge done.

## NEEDS HUMAN
1. Who may ping? — recommended: everyone

AUTOPILOT: NEEDS HUMAN"'
tick
expect_code 3
expect_has "OUTCOME needs-human propose"
expect_eq "$(labels_of 1)" "regent,regent-needs-human,regent-why:question"
lastc 1 | head -n 1 | grep -qxF '**Regent autopilot needs you** — Who may ping? — recommended: everyone. **To do:** answer in a comment on the issue, then remove `regent-needs-human`.' && ok || bad "headline: $(lastc 1 | head -n 1)"
comments_of 1 | grep -q '^Regent autopilot: needs a person (`propose`' && ok || bad "needs-human comment"
comments_of 1 | grep -q 'Who may ping?' && ok || bad "the question not in the comment"
git -C "$S/origin.git" show-ref -q --verify refs/heads/regent/1-add-ping && ok || bad "branch not pushed"
comments_of 1 | grep -qx 'Last Bash commands (audit log):' && comments_of 1 | grep -qx 'ls src' && ok || bad "the last Bash commands not in the comment"
[ -s "$WTROOT/1-add-ping/.autopilot/audit.jsonl" ] && ok || bad "no audit log in the worktree"
expect_eq "$(git -C "$WTROOT/1-add-ping" status --porcelain)" ""
[ -s "$H/audit/$(basename "$(dirname "$WTROOT")")/1.jsonl" ] && ok || bad "the audit log not stored"
name="needs-human skipped until a person removes the label; then the answers reach the propose session"
tick
expect_has "SKIP 1 regent-needs-human"
person_comment 1 alice "Everyone may ping."
person_label 1 -regent-needs-human
SC=""; rm -f "$T/claude.calls"
tick
expect_code 0
expect_has "INFO answers from the issue"
expect_has "PICK 1 propose"
grep -q 'and the answers in .autopilot/answers.md' "$T/claude.calls" && ok || bad "propose prompt without answers"
grep -q 'Everyone may ping.' "$WTROOT/1-add-ping/.autopilot/"answers-*.used.md 2>/dev/null && ok || bad "answers file"
expect_eq "$(labels_of 1)" "regent,regent-working"

name="needs-human after a write outside the step's profile: the branch is not pushed, the comment names the file"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario scope 'mkchange "$C" Draft 0 2; echo x > .gitlab-ci.yml; git add .gitlab-ci.yml; git commit -qm ci; result success 0.3 "Done.
AUTOPILOT: DONE"'
tick
expect_code 3
expect_has "OUTCOME needs-human propose"
expect_has "INFO not pushed: the step wrote outside its profile"
expect_eq "$(labels_of 1)" "regent,regent-needs-human,regent-why:question"
comments_of 1 | grep -qF '.gitlab-ci.yml` — protected_paths: .gitlab-ci.yml' && ok || bad "the file and the rule not in the comment"
git -C "$S/origin.git" show-ref -q --verify refs/heads/regent/1-add-ping && bad "branch pushed after a scope violation" || ok
name="… after the person removes the label the next step runs and the branch is pushed again"
SC=""
person_label 1 -regent-needs-human
tick
expect_has "PICK 1 "
[ -e "$WTROOT/1-add-ping/.autopilot/scope-violation" ] && bad "scope-violation marker kept" || ok
git -C "$S/origin.git" show-ref -q --verify refs/heads/regent/1-add-ping && ok || bad "branch not pushed after the person's go"

name="needs-human after an apply that adds a dependency: the branch is not pushed, the comment names it"
fresh github
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 1
scenario dep 'sed -i.bak "s/^- \[ \] T-/- [x] T-/" "ai/changes/$C/tasks.md"; rm -f "ai/changes/$C/tasks.md.bak"
printf "{ \"dependencies\": { \"evil-pkg\": \"6.6.6\" } }\n" > src/package.json; git add src/package.json
git commit -qam "feat: T-01"; result success 1.0 "Tasks done.
AUTOPILOT: DONE"'
tick
expect_code 3
expect_has "OUTCOME needs-human apply"
expect_has "INFO not pushed: a dependency change waits for a person (dependencies = park)"
expect_eq "$(labels_of 2)" "regent,regent-needs-human,regent-why:rule"
lastc 2 | head -n 1 | grep -qF "**Regent autopilot needs you** — apply stopped by a park rule — park rule: dependencies" && ok || bad "headline of a park rule: $(lastc 2 | head -n 1)"
grep -q "^needs-human$TAB""2$TAB""apply$TAB" "$H"/proj-*/human.tsv && ok || bad "human.tsv: $(cat "$H"/proj-*/human.tsv 2>&1)"
comments_of 2 | grep -qF '+ dependencies evil-pkg 6.6.6' && ok || bad "the dependency not in the comment"
git -C "$S/origin.git" show-ref -q --verify refs/heads/regent/2-in-flight && bad "branch pushed with a parked dependency" || ok

name="failed: over budget.per_task_usd → push, reason and spend, labels -working +failed"
fresh github "budget.per_task_usd = 0.4"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
tick
expect_code 3
expect_has "OUTCOME failed propose"
expect_eq "$(labels_of 1)" "regent,regent-failed"
comments_of 1 | grep -q '^Regent autopilot: failed (`propose`.*≈ \$0.50 spent' && ok || bad "failed comment: $(comments_of 1)"

name="retry: AUTOPILOT: FAILED → a one-line comment, labels unchanged, exit 3"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario fl 'result success 0.2 "Could not.
AUTOPILOT: FAILED"'
tick
expect_code 3
expect_has "OUTCOME retry propose"
expect_eq "$(labels_of 1)" "regent,regent-working"
comments_of 1 | tail -n 1 | grep -q '^propose did not advance · ≈ \$0.20 · attempt counted (attempts.max = 2) · hostA$' && ok || bad "retry comment"

# retries <every|first|off>: two failed attempts of one propose (attempts.max = 3) → the number of retry comments
retries() {
  fresh github "comments.retry = $1" "attempts.max = 3"
  issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
  scenario fl 'result success 0.2 "Could not.
AUTOPILOT: FAILED"'
  tick; tick
}
nretry() { jq '[.comments[] | select(.key == "1" and (.body | startswith("propose did not advance")))] | length' "$STATE"; }
name="comments.retry = every (default): a comment for each of two retries of one step"
retries every
expect_eq "$(nretry)" 2
expect_has "OUTCOME retry propose"
expect_eq "$(grep -c 'TICK 3 .*outcome=retry' "$H/ticks.log" | tr -d ' ')" 2
name="comments.retry = first: only the first attempt's comment; ticks.log keeps both outcomes"
retries first
expect_eq "$(nretry)" 1
expect_eq "$(grep -c 'TICK 3 .*outcome=retry' "$H/ticks.log" | tr -d ' ')" 2
name="comments.retry = off: no retry comment; ticks.log keeps both outcomes"
retries off
expect_eq "$(nretry)" 0
expect_eq "$(grep -c 'TICK 3 .*outcome=retry' "$H/ticks.log" | tr -d ' ')" 2
expect_eq "$(labels_of 1)" "regent,regent-working"

name="limit: no comment and no label change beyond the claim, exit 12"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario lim 'echo "You have hit your session limit" >&2; exit 1'
tick
expect_code 12
expect_has "OUTCOME limit propose"
expect_eq "$(ncomments 1)" 1
expect_eq "$(labels_of 1)" "regent,regent-working"

name="push refused for a branch outside branch_prefix (and for the base branch)"
fresh github
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '
  . "$1"; config_load >/dev/null; WT=$PWD; BRANCH=feature/x; push_branch; echo "rc=$?"
  BRANCH=master; CFG_BRANCH_PREFIX=ma; push_branch; echo "rc=$?"' _ "$AP" 2>&1)
expect_has "ERROR push refused: 'feature/x' does not start with branch_prefix 'regent/'"
expect_has "ERROR push refused: 'master' is the base branch"
[ "$(printf '%s\n' "$out" | grep -c '^rc=1$')" = 2 ] && ok || bad "push_branch return codes"

name="git.push_url: the push goes there, not to origin (still only branch_prefix branches)"
fresh github
git init -q --bare "$S/bot.git"
printf 'git.push_url = %s\n' "$S/bot.git" >> "$P/ai/autopilot.conf"
git -C "$P" branch -q regent/9-x
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '
  . "$1"; config_load >/dev/null; WT=$PWD; BRANCH=regent/9-x; push_branch; echo "rc=$?"
  BRANCH=master; push_branch; echo "rc=$?"' _ "$AP" 2>&1)
expect_has "INFO pushed regent/9-x to git.push_url"
git -C "$S/bot.git" show-ref -q --verify refs/heads/regent/9-x && ok || bad "branch not in git.push_url"
git -C "$S/origin.git" show-ref -q --verify refs/heads/regent/9-x && bad "branch pushed to origin" || ok
expect_has "ERROR push refused: 'master' does not start with branch_prefix"
git -C "$S/bot.git" show-ref -q --verify refs/heads/master && bad "master pushed" || ok

# ================================================================== per issue: autonomy, type, size ceiling (E3)
# fn <shell code>: autopilot.sh sourced in the project, the config loaded, then the code
fn() {
  out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '. "$1"; config_load >/dev/null || exit 9; eval "$2"' \
    _ "$AP" "$1" 2>&1)
}
AUTO_LABELS="regent regent,regent-spec regent,regent-auto regent,regent-auto,regent-spec"
AUTO_CODE='for l in '"$AUTO_LABELS"'; do printf "%s=%s " "$l" "$(issue_autonomy "$l")"; done'
name="autonomy = spec: every label combination stays spec (a label never raises)"
fresh github "autonomy = spec"
fn "$AUTO_CODE"
expect_eq "$out" "regent=spec regent,regent-spec=spec regent,regent-auto=spec regent,regent-auto,regent-spec=spec "
name="autonomy = mr: regent-spec lowers to spec (also beside regent-auto), regent-auto and no label keep mr"
fresh github "autonomy = mr"
fn "$AUTO_CODE"
expect_eq "$out" "regent=mr regent,regent-spec=spec regent,regent-auto=mr regent,regent-auto,regent-spec=spec "

TYPE_CODE='for l in regent regent,bug regent,refactor regent,bug,refactor regent,defect regent,enhancement; do printf "%s=%s " "$l" "$(issue_type "$l")"; done'
name="type: default type.* — bug → bugfix, refactor → refactor, both → bugfix (first in order), none → feature"
fresh github
fn "$TYPE_CODE"
expect_eq "$out" "regent=feature regent,bug=bugfix regent,refactor=refactor regent,bug,refactor=bugfix regent,defect=feature regent,enhancement=feature "
name="type: the config's line order decides between two matching labels; a comma list of labels per type"
fresh github "type.refactor = refactor" "type.bugfix = bug,defect" "type.feature = enhancement"
fn "$TYPE_CODE"
expect_eq "$out" "regent=feature regent,bug=bugfix regent,refactor=refactor regent,bug,refactor=refactor regent,defect=bugfix regent,enhancement=feature "
name="type: a label or a native value matches, case-insensitive and trimmed; the line order still decides; off = none"
fresh github "type.refactor = refactor" "type.bugfix =  bug , Incident "
fn 'printf "%s " "$(issue_type regent Bug,High)" "$(issue_type regent,BUG)" "$(issue_type regent incident)" \
     "$(issue_type regent,refactor Bug)" "$(issue_type regent Story)" "$(issue_type regent "")"'
expect_eq "$out" "bugfix bugfix bugfix refactor feature feature "
fresh github "type.bugfix = off" "type.feature = Story"
fn 'printf "%s " "$(issue_type regent,off)" "$(issue_type regent Bug)" "$(issue_type regent STORY)"'
expect_eq "$out" "feature feature feature "
name="priority: the rank of the first candidate a label or a native value matches (case-insensitive, trimmed); none → 99"
fresh github "priority = Highest, High ,Medium,Low,Lowest"
fn 'printf "%s " "$(_priority regent Bug,Highest)" "$(_priority regent Bug,high)" "$(_priority regent,lowest)" \
     "$(_priority regent Bug)" "$(_priority regent,High Lowest)"'
expect_eq "$out" "1 2 5 99 2 "
fresh github
fn 'printf "%s " "$(_priority regent,priority:medium)" "$(_priority regent priority:high)" "$(_priority regent,priority:low,priority:high)" "$(_priority regent)"'
expect_eq "$out" "2 1 1 99 "
fresh github "priority ="
fn 'printf "%s " "$(_priority regent,priority:high)"'
expect_eq "$out" "99 "

# jira_queue: select_queue on a list as the Jira adapter prints it (SELECT_LIST: no tracker call) — per queue row
# `key prio type native` (issue_type of the row's labels and native column); the rows' | are tabs
jira_queue() {
  fn 'TICK_TMP=$(mktemp -d "$PWD/../q.XXXXXX"); SELECT_LIST=$(printf "%s\n" \
      "PROJ-1|alice|regent|2026-11-10T10:00:00Z|Fix the crash|2026-11-10T10:00:00Z|Bug,High" \
      "PROJ-2|alice|regent|2026-11-11T10:00:00Z|Urgent story|2026-11-11T10:00:00Z|Story,Highest" \
      "PROJ-3|alice|regent|2026-11-09T10:00:00Z|Odd names|2026-11-09T10:00:00Z|regent-failed,regent-needs-human" \
      "PROJ-4|alice|regent,bug|2026-11-08T10:00:00Z|Old style|2026-11-08T10:00:00Z|" | tr "|" "\t")
    select_queue
    while IFS="$TAB" read -r cls prio created key labels title change native; do
      printf "%s %s %s %s|" "$key" "$prio" "$(issue_type "$labels" "$native")" "$native"
    done < "$QUEUE"'
}
name="select (Jira rows): a Bug without the bug label is a bugfix; Highest ranks before High; a native value is never a label"
fresh github "priority = Highest,High,Medium,Low,Lowest"
jira_queue
expect_eq "$out" "PROJ-2 1 feature Story,Highest|PROJ-1 2 bugfix Bug,High|PROJ-4 99 bugfix |PROJ-3 99 feature regent-failed,regent-needs-human|"
name="select (Jira rows): the native issue type decides allowed_types — a Bug skipped as type-not-allowed"
fresh github "allowed_types = feature" "priority = Highest,High,Medium,Low,Lowest"
jira_queue
expect_has "SKIP PROJ-1 type-not-allowed (bugfix; allowed_types = feature)"
expect_has "SKIP PROJ-4 type-not-allowed (bugfix; allowed_types = feature)"
expect_has "PROJ-2 1 feature Story,Highest|PROJ-3 99 feature regent-failed,regent-needs-human|"
name="size ceiling: max_size.<type> when set, else max_size"
fresh github "max_size = L" "max_size.bugfix = S"
fn 'printf "%s %s %s" "$(issue_max_size bugfix)" "$(issue_max_size feature)" "$(issue_max_size refactor)"'
expect_eq "$out" "S L L"

name="type not allowed: SKIP type-not-allowed, no tracker write, no session"
fresh github "allowed_types = bugfix"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
issue 2 alice regent,refactor 2026-11-10T11:00:00Z "Tidy up"
tick
expect_code 10
expect_has "SKIP 1 type-not-allowed (feature; allowed_types = bugfix)"
expect_has "SKIP 2 type-not-allowed (refactor; allowed_types = bugfix)"
expect_eq "$(writes)" 0
expect_eq "$(calls)" 0
expect_eq "$(labels_of 1)" regent

# ================================================================== regent-skip: a person keeps an issue out of the queue
# skip_queue <tracker>: select_queue on rows as each adapter's `list` prints them (SELECT_LIST: no tracker call); the
# queue's keys last
skip_queue() {
  fn 'CFG_TRACKER='"$1"'; CFG_REWORK=auto; CFG_SYNC_BASE=merge; TICK_TMP=$(mktemp -d "$PWD/../q.XXXXXX"); SELECT_LIST=$(printf "%s\n" \
      "K-1|alice|regent,regent-skip|2026-11-10T10:00:00Z|Not now|2026-11-10T10:00:00Z|" \
      "K-2|alice|regent|2026-11-11T10:00:00Z|Go on|2026-11-11T10:00:00Z|" \
      "K-3|alice|regent,regent-review,regent-rework,regent-skip|2026-11-12T10:00:00Z|In review|2026-11-12T10:00:00Z|" \
      "K-4|alice|regent,regent-spec-review,regent-approved,regent-skip|2026-11-12T10:00:00Z|Approved|2026-11-12T10:00:00Z|" \
      "K-5|mallory|regent,regent-skip|2026-11-12T10:00:00Z|Foreign|2026-11-12T10:00:00Z|" | tr "|" "\t")
    select_queue; echo "queue: $(cut -f4 "$QUEUE" | tr "\n" " ")foreign=$FOREIGN"'
}
fresh github
for t in github gitlab trello jira; do
  name="regent-skip on $t: skipped whatever else its labels say (rework, an approved Draft); the others run; a foreign author stays silent"
  skip_queue "$t"
  for k in K-1 K-3 K-4; do expect_has "SKIP $k regent-skip (kept out of the queue by a person)"; done
  expect_not "SKIP K-5"
  expect_has "queue: K-2 foreign=1"
done

name="regent-skip on a new issue: SKIP, no tracker write, no session; status --tracker counts it; removed → picked at the next tick"
fresh github
issue 1 alice regent,regent-skip 2026-11-10T10:00:00Z "Add ping"
tick
expect_code 10
expect_has "SKIP 1 regent-skip (kept out of the queue by a person)"
expect_eq "$(writes)" 0
expect_eq "$(calls)" 0
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
  REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" \
  FAKE_LOG="$LOG" "$BASH" "$AP" status --tracker 2>&1)
expect_has "SKIP 1 regent-skip (kept out of the queue by a person)"
expect_has "runnable issues: 0 (1 skipped, 0 of a foreign author)"
person_label 1 -regent-skip
tick
expect_code 0
expect_has "PICK 1 propose"
name="regent-skip on an issue in progress: no next step, its worktree, branch and labels stay; removed → it goes on where it was"
person_label 1 +regent-skip
before=$(git -C "$WTROOT/1-add-ping" rev-parse HEAD); n=$(calls); w=$(writes)
tick
expect_code 10
expect_has "SKIP 1 regent-skip (kept out of the queue by a person)"
expect_eq "$(calls)" "$n"
expect_eq "$(writes)" "$w"
expect_eq "$(git -C "$WTROOT/1-add-ping" rev-parse HEAD)" "$before"
expect_eq "$(labels_of 1)" "regent,regent-skip,regent-working"
person_label 1 -regent-skip
tick
expect_has "PICK 1 "
expect_not "PICK 1 propose"

name="type from GitHub's issue type: an issue typed Bug without the bug label is picked as a bugfix"
fresh github "allowed_types = bugfix"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping" Feature
issue 2 alice regent 2026-11-10T11:00:00Z "Fix login" Bug
tick
expect_has "SKIP 1 type-not-allowed (feature; allowed_types = bugfix)"
expect_has "PICK 2 propose est=4.00 remaining=100.00 size=M type=bugfix"
grep -q -- '-p /regent:propose 2-fix-login --type bugfix — unattended' "$T/claude.calls" && ok || bad "--type bugfix: $(cat "$T/claude.calls")"
expect_eq "$(labels_of 2)" "regent,regent-working"

name="status on GitLab: issue_type incident with type.bugfix = bug,incident → type=bugfix; the rows parse whole"
fresh gitlab "type.bugfix = bug,incident"
issue 5 alice regent 2026-11-10T10:00:00Z "Outage" incident
issue 6 alice regent,priority:high 2026-11-10T11:00:00Z "Add ping" issue
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
  REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" \
  FAKE_LOG="$LOG" "$BASH" "$AP" status --tracker 2>&1)
expect_has "issue 6: type=feature autonomy=spec max_size=M — Add ping"
expect_has "issue 5: type=bugfix autonomy=spec max_size=M — Outage"
expect_has "runnable issues: 2 (0 skipped, 0 of a foreign author)"
[ "$(printf '%s\n' "$out" | grep -n '^issue ' | cut -d: -f2 | tr '\n' ' ')" = "issue 6 issue 5 " ] && ok || bad "priority order (6 carries priority:high)"

name="careful start: a bug in mr mode — --type bugfix in the propose prompt, max_size.bugfix in the session's env"
fresh github "autonomy = mr" "allowed_types = bugfix" "max_size.bugfix = S"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
issue 2 alice regent,bug 2026-11-10T11:00:00Z "Fix login"
tick
expect_code 0
expect_has "SKIP 1 type-not-allowed"
expect_has "PICK 2 propose est=4.00 remaining=100.00 size=M type=bugfix autonomy=mr max_size=S"
grep -q -- '-p /regent:propose 2-fix-login --type bugfix — unattended' "$T/claude.calls" && ok || bad "--type bugfix: $(cat "$T/claude.calls")"
grep -q 'ENV tracker=unset autonomy=mr max_size=S' "$T/claude.calls" && ok || bad "env: $(cat "$T/claude.calls")"

name="mr + regent-spec on the issue: the session runs as spec, the Draft goes to spec-review (not park)"
fresh github "autonomy = mr"
issue 3 alice regent,regent-spec 2026-11-10T10:00:00Z "Add ping"
tick
expect_has "PICK 3 propose est=4.00 remaining=100.00 size=M type=feature autonomy=spec max_size=M"
grep -q 'ENV tracker=unset autonomy=spec max_size=M' "$T/claude.calls" && ok || bad "env: $(cat "$T/claude.calls")"
grep -q -- '--type' "$T/claude.calls" && bad "--type for a feature" || ok
tick
expect_has "PICK 3 spec-review est=0.00"
expect_eq "$(labels_of 3)" "regent,regent-spec,regent-spec-review"

name="mr + regent-auto: the whole cycle (the proposal approved in the session, then apply)"
fresh github "autonomy = mr"
issue 4 alice regent,regent-auto 2026-11-10T10:00:00Z "Add ping"
tick; tick
grep -q 'ENV tracker=unset autonomy=mr' "$T/claude.calls" && ok || bad "env: $(cat "$T/claude.calls")"
expect_has "PICK 4 apply"
name="spec + regent-auto: the label does not raise — the session runs as spec"
fresh github "autonomy = spec"
issue 5 alice regent,regent-auto 2026-11-10T10:00:00Z "Add ping"
tick; tick
grep -q 'ENV tracker=unset autonomy=spec' "$T/claude.calls" && ok || bad "env: $(cat "$T/claude.calls")"
expect_has "PICK 5 spec-review"

name="status: each runnable issue with its type, effective autonomy and size ceiling"
fresh github "autonomy = mr" "allowed_types = bugfix,feature" "max_size.bugfix = S"
issue 1 alice regent,bug,regent-spec 2026-11-10T10:00:00Z "Fix login"
issue 2 alice regent 2026-11-10T11:00:00Z "Add ping"
issue 3 alice regent,refactor 2026-11-10T12:00:00Z "Tidy up"
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" \
  REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" "$BASH" "$AP" status --tracker 2>&1)
code=$?
expect_code 0
expect_has "issue 1: type=bugfix autonomy=spec max_size=S — Fix login"
expect_has "issue 2: type=feature autonomy=mr max_size=M — Add ping"
expect_not "issue 3:"
expect_has "runnable issues: 2 (1 skipped, 0 of a foreign author)"
expect_eq "$(writes)" 0

# ================================================================== end to end, autonomy = mr
name="GitHub, mr: propose → apply → verify → deliver; PR via the REST API, labels +regent-review"
fresh github "autonomy = mr"
issue 7 alice regent 2026-11-10T10:00:00Z "Add ping endpoint"
for i in 1 2 3 4; do tick; done
expect_code 0
expect_has "PICK 7 deliver est=0.00"
expect_has "OUTCOME deliver deliver"
expect_eq "$(labels_of 7)" "regent,regent-review"
expect_log "CALL POST https://api.github.com/repos/acme/app/pulls"
expect_eq "$(jq -r '.mrs[0] | "\(.title)|\(.draft)|\(.source)"' "$STATE")" "Add ping endpoint|false|regent/7-add-ping-endpoint"
body=$(jq -r '.mrs[0].body' "$STATE")
printf '%s\n' "$body" | grep -q 'Adds GET /ping answering pong' && ok || bad "Stage 9 text not in the PR"
printf '%s\n' "$body" | grep -q '^Verdict: PASS' && ok || bad "verdict not in the PR"
printf '%s\n' "$body" | grep -q 'route name' && ok || bad "assumptions not in the PR"
printf '%s\n' "$body" | grep -q '≈ \$2.30 in sessions' && ok || bad "total cost not in the PR"
printf '%s\n' "$body" | grep -qx 'Closes #7' && ok || bad "Closes not in the PR"
printf '%s\n' "$body" | grep -qx '<summary>What autopilot ran</summary>' && ok || bad "audit block not in the PR"
printf '%s\n' "$body" | grep -qF -- '- **Sessions:** 3 (apply 1, propose 1, verify 1) · **tool calls:** 3' && ok || bad "audit summary not in the PR"
printf '%s\n' "$body" | grep -qF -- '- **Bash commands (first word):** `ls` 3' && ok || bad "audit Bash commands not in the PR"
expect_eq "$(wc -l < "$H/audit/$(basename "$(dirname "$WTROOT")")/7.jsonl" | tr -d ' ')" 3
comments_of 7 | tail -n 1 | grep -q '^Regent autopilot: delivered on hostA, branch `regent/7-add-ping-endpoint` — https://github.com/acme/app/pull/1' && ok || bad "deliver comment"
[ -e "$WTROOT/7-add-ping-endpoint" ] && bad "worktree not removed" || ok
git -C "$P" show-ref -q --verify refs/heads/regent/7-add-ping-endpoint && ok || bad "the branch did not stay"
expect_eq "$(git -C "$S/origin.git" rev-parse regent/7-add-ping-endpoint)" "$(git -C "$P" rev-parse regent/7-add-ping-endpoint)"
name="… then the issue is done for autopilot"
tick
expect_code 10; expect_has "SKIP 7 regent-review"

# ================================================================== archive = in-mr (docs/autopilot.md#archive)
name="GitHub, in-mr: propose → apply → verify → archive and deliver in one tick; the PR carries the archive"
fresh github "autonomy = mr" "archive = in-mr"
issue 7 alice regent 2026-11-10T10:00:00Z "Add ping endpoint"
for i in 1 2 3; do tick; done
expect_has "OUTCOME advanced verify"
tick
expect_code 0
expect_has "PICK 7 archive est=1.50"
expect_has "OUTCOME deliver archive"
expect_has "TICK 0 phase=window picked=7 step=archive outcome=deliver"
expect_eq "$(labels_of 7)" "regent,regent-review"
c=7-add-ping-endpoint
body=$(jq -r '.mrs[0].body' "$STATE")
printf '%s\n' "$body" | grep -qx '## Archive' && ok || bad "no ## Archive block in the PR: $body"
printf '%s\n' "$body" | grep -qF "| 2026-11-16 | $c | feature | A ping endpoint. |" && ok || bad "no History row in the PR: $body"
printf '%s\n' "$body" | grep -qF -- '- `ai/specs/demo.md`' && ok || bad "the changed spec file is not listed in the PR: $body"
printf '%s\n' "$body" | grep -qF "ai/changes/archive/2026-11-16-$c" && ok || bad "the archived directory is not named in the PR: $body"
printf '%s\n' "$body" | grep -qx 'NO FINDINGS' && ok || bad "no retrospective line in the PR: $body"
printf '%s\n' "$body" | grep -qF '(`ai/changes/archive/2026-11-16-7-add-ping-endpoint/verification.md`)' && ok || bad "the verification path is not the archived one: $body"
printf '%s\n' "$body" | grep -qx 'Closes #7' && ok || bad "Closes not in the PR"
printf '%s\n' "$body" | grep -qF 'sessions · branch' && ok || bad "no cost line"
comments_of 7 | tail -n 1 | grep -q "^Regent autopilot: delivered on hostA, branch \`regent/$c\` — https://github.com/acme/app/pull/1 · archived in the MR\. ≈ " && ok || bad "deliver comment: $(comments_of 7 | tail -n 1)"
awk -F '\t' '$3 == "7" && $4 == "archive"' "$H/ledger.tsv" | grep -q . && ok || bad "no ledger row of the issue key with step archive: $(cat "$H/ledger.tsv")"
expect_eq "$(git -C "$S/origin.git" log --format=%s "regent/$c" | grep -c '^chore: archive')" 1
git -C "$S/origin.git" show -s --format=%B "regent/$c" | grep -qx "Regent-Archive: $c" || git -C "$S/origin.git" log --format=%B "regent/$c" | grep -qx "Regent-Archive: $c" && ok || bad "no trailer on the pushed branch"
git -C "$S/origin.git" cat-file -e "regent/$c:ai/changes/$c/proposal.md" 2>/dev/null && bad "ai/changes/$c on the pushed branch" || ok
git -C "$S/origin.git" cat-file -e "regent/$c:ai/changes/archive/2026-11-16-$c/proposal.md" && ok || bad "no archived directory on the pushed branch"
[ -e "$WTROOT/$c" ] && bad "worktree not removed" || ok
name="… the report counts the issue as delivered (a deliver outcome)"
expect_eq "$(grep -c 'picked=7 step=archive outcome=deliver' "$H/ticks.log")" 1
name="… then the issue is done for autopilot"
tick
expect_code 10; expect_has "SKIP 7 regent-review"

name="in-mr with scope = warn: a file outside Affected Files read before the archive reaches the PR"
fresh github "autonomy = mr" "archive = in-mr" "scope = warn"
issue 7 alice regent 2026-11-10T10:00:00Z "Add ping endpoint"
tick
scenario ascope 'echo "// outside" > docs-extra.md; git add -f docs-extra.md; git commit -q -m "feat: outside"
sed -i.bak "s/^- \[ \] T-/- [x] T-/" ai/changes/$C/tasks.md; rm -f ai/changes/$C/tasks.md.bak; git commit -qam "feat: tasks"
result success 1.0 "Tasks done.
AUTOPILOT: DONE"'
tick
SC=""
tick; tick
expect_has "OUTCOME deliver archive"
jq -r '.mrs[0].body' "$STATE" | grep -qF '**WARN** files outside Affected Files: `docs-extra.md`' && ok || bad "no scope WARN in the PR: $(jq -r '.mrs[0].body' "$STATE")"

name="in-mr, an SDD directory sdd: the archive goes under sdd/ and the PR names it"
FRESH_SD=sdd fresh github "autonomy = mr" "archive = in-mr"
issue 8 alice regent 2026-11-10T10:00:00Z "Add ping endpoint"
for i in 1 2 3 4; do tick; done
expect_has "OUTCOME deliver archive"
git -C "$S/origin.git" cat-file -e "regent/8-add-ping-endpoint:sdd/changes/archive/2026-11-16-8-add-ping-endpoint/proposal.md" && ok || bad "no archived directory under sdd/"
git -C "$S/origin.git" cat-file -e "regent/8-add-ping-endpoint:ai" 2>/dev/null && bad "an ai/ directory on the branch" || ok
jq -r '.mrs[0].body' "$STATE" | grep -qF -- '- `sdd/specs/demo.md`' && ok || bad "PR: $(jq -r '.mrs[0].body' "$STATE")"

name="in-mr: a new issue's whole-cycle estimate includes the archive session (the weekly budget check)"
fresh github "autonomy = mr" "archive = in-mr" "budget.weekly_usd = 17"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping endpoint"
tick
expect_code 12
expect_has "SKIP 1 whole cycle est=17.50 > weekly remaining=17.00"
name="… the same budget without in-mr: the cycle is 16.00 and fits"
fresh github "autonomy = mr" "budget.weekly_usd = 17"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping endpoint"
tick
expect_code 0
expect_has "PICK 1 propose est=4.00"

name="in-mr: the archive estimate is the median of ≥ 3 usage runs of /regent:archive of that size"
fresh github "autonomy = mr" "archive = in-mr"
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Sized"
mkdir -p "$P/ai/changes/archive/2026-01-01-old"
printf 'Total: 2 tasks | Size: S\n' > "$P/ai/changes/archive/2026-01-01-old/tasks.md"
for r in 1:0.50 2:0.70 3:0.60; do
  printf 'R\tr%s\told\t/regent:archive\t1.5.0\ts\t0\t1\t1\t1\n' "${r%%:*}"
  printf 'M\tr%s\topus\tmedium\tmain\t1\t1\t0\t0\t0\t1\t%s\n' "${r%%:*}" "${r#*:}"
done > "$S/usage.tsv"
REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" fn 'TICK_TMP=$(mktemp -d); select_estimate archive S; _cycle_estimate S; rm -rf "$TICK_TMP"'
expect_eq "$out" "$(printf "0.60\n%s" "$(awk 'BEGIN { printf "%.2f", 2 + 1.5 * 3 + 2 + 0.6 }')")"

name="usage records: one session cache for the project, the per-directory caches of an earlier version copied in once"
fresh github
pd="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
mkdir -p "$pd/usage-cache/-old-wt-dir"
printf 'R\told-session-run\n' > "$pd/usage-cache/-old-wt-dir/sess-1.tsv"; printf 'state\n' > "$pd/usage-cache/-old-wt-dir/sess-1.state"
mkdir -p "$pd/usage-cache/project"; printf 'mine\n' > "$pd/usage-cache/project/sess-2.tsv"
printf 'old\n' > "$pd/usage-cache/-old-wt-dir/sess-2.tsv"
fn 'TICK_TMP=$(mktemp -d); _usage_records >/dev/null; rm -rf "$TICK_TMP"'
[ "$(cat "$pd/usage-cache/project/sess-1.tsv" 2>/dev/null)" = "R	old-session-run" ] && ok || bad "sess-1.tsv not merged"
[ -f "$pd/usage-cache/project/sess-1.state" ] && ok || bad "sess-1.state not merged"
expect_eq "$(cat "$pd/usage-cache/project/sess-2.tsv")" "mine"
[ -f "$pd/usage-cache/.merged" ] && ok || bad "no .merged marker"
rm -f "$pd/usage-cache/project/sess-1.tsv"
fn 'TICK_TMP=$(mktemp -d); _usage_records >/dev/null; rm -rf "$TICK_TMP"'
[ -e "$pd/usage-cache/project/sess-1.tsv" ] && bad "merged a second time" || ok

name="usage records: ONE usage.sh --tsv call, from the project root, on the project's cache (an autopilot worktree's transcript directory adds no call)"
fresh github
pd="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
mkdir -p "$S/fakeh" "$S/cc/projects/$(printf '%s' "$pd/wt/7-add-ping" | sed 's/[^A-Za-z0-9]/-/g')" "$pd/wt/7-add-ping"
printf '#!/usr/bin/env bash\necho "$PWD|${REGENT_TRANSCRIPTS-unset}|$*" >> "%s/usage-calls"\n' "$S" > "$S/fakeh/usage.sh"
fn 'export REGENT_TRANSCRIPTS=/the/runners/own; CLAUDE_CONFIG_DIR="'"$S"'/cc"; HERE="'"$S"'/fakeh"; TICK_TMP=$(mktemp -d); _usage_records >/dev/null; rm -rf "$TICK_TMP"'
expect_eq "$(wc -l < "$S/usage-calls" | tr -d ' ')" 1
expect_eq "$(cat "$S/usage-calls")" "$(cd "$P" && pwd)|unset|--tsv --cache $pd/usage-cache/project"

name="SDD directory sdd (dir in .claude/regent.conf): spec → approve → apply → verify → deliver, every path under sdd/"
FRESH_SD=sdd fresh github "autonomy = spec"
issue 8 alice regent 2026-11-10T10:00:00Z "Add ping endpoint"
tick; tick
expect_has "OUTCOME spec-review spec-review"
jq -r '.mrs[0].body' "$STATE" | grep -qF 'review `sdd/changes/8-add-ping-endpoint/` on this branch' && ok || bad "draft PR body: $(jq -r '.mrs[0].body' "$STATE")"
git -C "$S/origin.git" cat-file -e regent/8-add-ping-endpoint:sdd/changes/8-add-ping-endpoint/proposal.md && ok || bad "no proposal under sdd/ on the branch"
git -C "$S/origin.git" cat-file -e regent/8-add-ping-endpoint:ai 2>/dev/null && bad "an ai/ directory on the branch" || ok
person_label 8 +regent-approved
for i in 1 2 3 4; do tick; done
expect_has "OUTCOME deliver deliver"
expect_eq "$(git -C "$S/origin.git" show regent/8-add-ping-endpoint:sdd/changes/8-add-ping-endpoint/proposal.md | grep -c '| Status | Approved |')" 1
body=$(jq -r '.mrs[0].body' "$STATE")
printf '%s\n' "$body" | grep -qF '(`sdd/changes/8-add-ping-endpoint/verification.md`)' && ok || bad "verification path not in the PR: $body"
grep -q '^ENV .* sdd=sdd$' "$T/claude.calls" && ok || bad "the session's SDD directory: $(grep '^ENV' "$T/claude.calls" | tail -n 1)"
name="… a disabled config names sdd/autopilot.conf"
sed -i.bak 's/^enabled = true/enabled = false/' "$P/sdd/autopilot.conf"; rm -f "$P/sdd/autopilot.conf.bak"
tick
expect_code 11; expect_has "INFO disabled (enabled = false in sdd/autopilot.conf)"

name="GitLab, spec then mr: the draft MR by push options, approve, the cycle, the MR ready with the description"
fresh gitlab "autonomy = spec"
issue 5 alice regent 2026-11-10T10:00:00Z "Fix login"
tick; tick
expect_has "OUTCOME spec-review spec-review"
grep -qx 'PUSHOPT merge_request.create' "$PUSHLOG" && ok || bad "push option create: $(cat "$PUSHLOG")"
grep -qx 'PUSHOPT merge_request.target=master' "$PUSHLOG" && ok || bad "push option target"
grep -qx 'PUSHOPT merge_request.title=Draft: Fix login' "$PUSHLOG" && ok || bad "push option title"
expect_log "CALL PUT https://git.example.com/api/v4/projects/acme%2Fapp/merge_requests/1"
expect_eq "$(jq -r '.mrs | length' "$STATE")" 1
expect_eq "$(jq -r '.mrs[0] | "\(.title)|\(.draft)"' "$STATE")" "Draft: Fix login|true"
expect_eq "$(labels_of 5)" "regent,regent-spec-review"
person_label 5 +regent-approved
for i in 1 2 3 4; do tick; done
expect_has "OUTCOME deliver deliver"
expect_eq "$(labels_of 5)" "regent,regent-review"
expect_eq "$(jq -r '.mrs | length' "$STATE")" 1
expect_eq "$(jq -r '.mrs[0] | "\(.title)|\(.draft)"' "$STATE")" "Fix login|false"
jq -r '.mrs[0].body' "$STATE" | grep -q 'route name' && ok || bad "assumptions not in the MR"
jq -r '.mrs[0].body' "$STATE" | grep -qx 'Closes #5' && ok || bad "Closes not in the MR"
grep -qx 'PUSHOPT merge_request.title=Fix login' "$PUSHLOG" && ok || bad "deliver push options"

name="the PR after a re-verify: each stage and each AC with its last status over the rounds"
fresh github "autonomy = mr"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 1
(cd "$WTROOT/2-in-flight" && h=$(git rev-parse HEAD) && cat > ai/changes/2-in-flight/verification.md <<VER
# Verification: 2-in-flight

Verdict: PASS
Date: 2026-11-16
Commit HEAD: $h

## Run 1 — 2026-11-15

Verdict: FAIL
Commit HEAD: $h

| # | Stage | Status |
|---|-------|--------|
| 1 | Tests | ⚠️ run one |
| 2 | Spec Compliance | ✅ 2/2 |
| 3 | Code Review | 🔴 open question |
| 6 | Security Review | ✅ |

### AC coverage (from Stage 2)

| REQ/AC | Test | Status |
|--------|------|--------|
| REQ-001/AC-1 | ping.test.ts › pong | ⚠️ PARTIAL |
| REQ-001/AC-2 | ping.test.ts › twice | ✅ |

### Issues

| File | Note |
|------|------|
| src/a.ts | not a stage |

## Re-verify 2 — 2026-11-16

Verdict: PASS
Commit HEAD: $h

| # | Stage | Status |
|---|-------|--------|
| 1 | Tests | ✅ run two |
| 3 | Code Review | ✅ answered |

### AC coverage (changed rows)

| REQ/AC | Test | Status |
|--------|------|--------|
| REQ-001/AC-1 | ping.test.ts › pong again | ✅ |
VER
git add -f ai/changes/2-in-flight/verification.md && git commit -qm "docs: verify 2-in-flight")
tick
expect_has "PICK 2 deliver est=0.00"
body=$(jq -r '.mrs[0].body' "$STATE")
expect_eq "$(printf '%s\n' "$body" | sed -n '/^## Verification/,/^### Acceptance/p' | grep '^|')" "| # | Stage | Status |
|---|-------|--------|
| 1 | Tests | ✅ run two |
| 2 | Spec Compliance | ✅ 2/2 |
| 3 | Code Review | ✅ answered |
| 6 | Security Review | ✅ |"
expect_eq "$(printf '%s\n' "$body" | sed -n '/^### Acceptance criteria/,/^## Decisions/p' | grep '^|')" "| REQ/AC | Test | Status |
|--------|------|--------|
| REQ-001/AC-1 | ping.test.ts › pong again | ✅ |
| REQ-001/AC-2 | ping.test.ts › twice | ✅ |"

name="a smoke check that was needed and could not run: the MR names the reason and the steps to do by hand"
fresh github "autonomy = mr"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 1 PASS
(cd "$WTROOT/2-in-flight" && printf '\n| # | Stage | Status |\n|---|-------|--------|\n| 8 | Smoke Check | ⚠️ not run — no database here |\n\n### Smoke by hand\n\n1. open /ping → pong\n' >> ai/changes/2-in-flight/verification.md \
  && git add -f ai/changes/2-in-flight/verification.md && git commit -qm "docs: verify 2-in-flight")
tick
expect_has "PICK 2 deliver est=0.00"
body=$(jq -r '.mrs[0].body' "$STATE")
expect_eq "$(printf '%s\n' "$body" | grep -A4 '^\*\*WARN\*\* Smoke')" "**WARN** Smoke: not run — no database here

By hand, before the merge:

1. open /ping → pong"

name="the decisions of a verify session (Issues of verification.md) stand beside the proposal's, each once over the rounds"
fresh github "autonomy = mr"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 1 PASS
(cd "$WTROOT/2-in-flight" && printf '\n### Issues\n\n- [Stage 3] 🟡 ASSUMPTION (autopilot): Type check of n now? — later; rejected: now (LOW, never reached)\n- [Stage 3] 🟡 a plain warning\n\n## Re-verify 2 — 2026-11-16\n\n- [Stage 3] 🟡 ASSUMPTION (autopilot): Type check of n now? — later; rejected: now (LOW, never reached)\n- [Stage 4] 🟡 **ASSUMPTION (autopilot):** the name of a test\n' >> ai/changes/2-in-flight/verification.md \
  && git add -f ai/changes/2-in-flight/verification.md && git commit -qm "docs: verify 2-in-flight")
tick
expect_has "PICK 2 deliver est=0.00"
body=$(jq -r '.mrs[0].body' "$STATE")
expect_eq "$(printf '%s\n' "$body" | sed -n '/^## Decisions/,/^---/p' | grep '^- .*/regent:verify')" "- **Type check of n now?** — later; rejected: now (LOW, never reached) (/regent:verify, Stage 3)
- the name of a test (/regent:verify, Stage 4)"
expect_eq "$(printf '%s\n' "$body" | sed -n '/^## Decisions/,/^---/p' | grep -c 'route name\|none recorded')" "$(jq -r '.mrs[0].body' "$STATE" | grep -c 'route name')"

name="… one round in the older layout (## AC coverage, no run heading): the same tables"
fresh github "autonomy = mr"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 1 PASS
tick
body=$(jq -r '.mrs[0].body' "$STATE")
expect_eq "$(printf '%s\n' "$body" | grep '^| [0-9]')" "| 1 | Tests | ✅ |
| 6 | Security Review | ✅ |"
expect_eq "$(printf '%s\n' "$body" | grep -c '^| REQ-001/AC-1 | ping.test.ts › pong | ✅ |$')" 1

# ================================================================== step outcomes and safety (H4)
name="denials = warn: an advanced step's comment counts its denied tool calls"
fresh github "denials = warn" "autonomy = mr"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario warn 'mkchange "$C" Approved 0 2
jq -cn "{type: \"result\", subtype: \"success\", is_error: false, total_cost_usd: 0.5, session_id: \"s\", result: \"Done.\nAUTOPILOT: DONE\", errors: [],
  permission_denials: [{tool_name: \"Bash\", tool_use_id: \"x\", tool_input: {command: \"curl https://x.invalid\"}}, {tool_name: \"Read\", tool_use_id: \"y\", tool_input: {file_path: \"/etc/a\"}}]}"'
tick
expect_code 0
expect_has "WARN  2 denied tool call(s) in an advanced step"
expect_eq "$(comments_of 1 | tail -n 1)" "propose done · ≈ \$0.50 · 0/2 · hostA · 2 denied tool calls"

name="a dirty worktree at the step start: the step comment says it was set aside"
fresh github
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 1
echo leftover > "$WTROOT/2-in-flight/notes.txt"
tick
expect_code 0
expect_has "PICK 2 apply"
c=$(comments_of 2 | tail -n 1)
case "$c" in "apply done · ≈ \$1.00 · 1/1 · hostA · set aside 1 uncommitted file(s) on hostA: $WTROOT/2-in-flight/.autopilot/set-aside-"*) ok ;;
  *) bad "step comment: $c" ;; esac
[ -f "$WTROOT/2-in-flight/notes.txt" ] && bad "the untracked file stayed" || ok

name="REGENT_GIT_TOKEN: the token is not in ticks.log, not in setup_cmd's environment (nor the helper), not in the session"
fresh github "git.push_url = https://git.example.com/acme/app.git" "setup_cmd = env > runner.env.out; mv runner.env.out .autopilot/"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario gitenv 'env > .autopilot/session.env.out; mkchange "$C" Draft 0 2; result success 0.5 "Proposal Draft.
AUTOPILOT: DONE"'
tick REGENT_GIT_TOKEN=tok-GIT-SECRET
expect_code 0; expect_has "OUTCOME advanced propose"
expect_not "tok-GIT-SECRET"
[ -s "$WTROOT/1-add-ping/.autopilot/runner.env.out" ] && ok || bad "setup_cmd did not run"
grep -qE 'tok-GIT-SECRET|tok-SECRET|^GIT_CONFIG_(COUNT|KEY_|VALUE_)' "$WTROOT/1-add-ping/.autopilot/runner.env.out" && bad "setup_cmd sees a secret or the helper" || ok
grep -qF tok-GIT-SECRET "$H/ticks.log" && bad "the token is in ticks.log" || ok
grep -qF tok-GIT-SECRET "$WTROOT/1-add-ping/.autopilot/session.env.out" && bad "the session sees the token" || ok
grep -q '^GIT_CONFIG_COUNT=1$' "$WTROOT/1-add-ping/.autopilot/session.env.out" && ok || bad "the session's GIT_CONFIG_COUNT is not 1"

# ================================================================== remote stop (E6)
name="remote stop: regent-stop on an issue of an allowed author → kill switch file, exit 11, no work"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
issue 2 Bob regent-stop 2026-11-10T10:00:00Z "Stop it"
tick
expect_code 11
expect_has "INFO remote stop: issue 2 carries regent-stop (by Bob)"
expect_has "TICK 11 "
grep -q 'by the regent-stop label on issue 2 (Bob)' "$H/STOP" 2>/dev/null && ok || bad "kill switch file: $(cat "$H/STOP" 2>/dev/null)"
expect_eq "$(grep -c '^CALL' "$LOG" | tr -d ' ')" 1
expect_eq "$(calls)" 0
name="… stopped while the label is there; resume alone does not restart; label removed + resume → work again"
(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" "$AP" resume >/dev/null)
tick
expect_code 11; expect_has "INFO remote stop: issue 2"
person_label 2 -regent-stop
tick
expect_code 11; expect_has "INFO kill switch set"
(cd "$P" && REGENT_AUTOPILOT_HOME="$H" "$BASH" "$AP" resume >/dev/null)
tick
expect_code 0; expect_has "PICK 1 propose"

name="remote stop: regent-stop by a foreign author is ignored"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
issue 2 mallory regent-stop 2026-11-10T10:00:00Z "Stop it"
tick
expect_code 0
expect_has "INFO regent-stop on issue 2 ignored: mallory is not in allowed_authors"
[ -e "$H/STOP" ] && bad "kill switch set by a foreign author" || ok

name="remote stop: an API error at the check → exit 2 before any other call (fail closed)"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
tick FAKE_STOP_FAIL=1
expect_code 2
expect_has "ERROR the regent-stop check failed"
expect_has "TICK 2 "
expect_eq "$(grep -c '^CALL' "$LOG" | tr -d ' ')" 1
expect_eq "$(calls)" 0

name="remote stop: a running session is killed within the poll interval → stopped, no attempt, labels kept"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario stop "touch '$H/STOP'; sleep 90; result success 0.1 'late
AUTOPILOT: DONE'"
t0=$(date +%s)
tick REGENT_AUTOPILOT_STOP_POLL=1
el=$(( $(date +%s) - t0 ))
expect_code 11
expect_has "OUTCOME stopped propose"
[ "$el" -lt 60 ] && ok || bad "the session was not killed in time (${el}s)"
expect_eq "$(labels_of 1)" "regent,regent-working"
comments_of 1 | tail -n 1 | grep -q '^Regent autopilot: stopped by kill switch on hostA (`propose`, branch `regent/1-add-ping`) — no attempt counted' \
  && ok || bad "stopped comment: $(comments_of 1 | tail -n 1)"
expect_eq "$(awk -F '\t' '$1 == "propose" { print $2 }' "$WTROOT/1-add-ping/.autopilot/attempts" 2>/dev/null)" ""
git -C "$S/origin.git" show-ref -q --verify refs/heads/regent/1-add-ping && bad "branch pushed after a stop" || ok

name="the token never reaches the output or curl's command line"
grep -rqF tok-SECRET "$T/claude.calls" && bad "token seen by claude" || ok

# ================================================================== the ledger: tick id and the prune
name="tick_end: spent= counts this tick's own lines — a foreign project's lines of the tick and a prune in between do not change it"
fresh github
issue 3 alice regent 2026-11-10T10:00:00Z "Ledger demo"
# an older line of this project, from another tick: never this tick's spend
printf '%s\tproj\t2\tverify\t9\ts\t1-1\n' $((NOW - 3600)) >> "$H/ledger.tsv"
DAYS40=$((NOW - 40 * 86400))
scenario ledger "printf '%s\tother\tX\tapply\t7\ts\t%s\n' $NOW \"\$REGENT_AUTOPILOT_TICK\" >> '$H/ledger.tsv'
printf '%s\tproj\t3\tpropose\t0.25\ts\t%s\n' $NOW \"\$REGENT_AUTOPILOT_TICK\" >> '$H/ledger.tsv'
printf '%s\tproj\tY\tapply\t2\ts\t-\n' $DAYS40 >> '$H/ledger.tsv'
rm -f '$H/ledger.pruned'
REGENT_AUTOPILOT_HOME='$H' bash -c '. \"\$1\"; . \"\$2\"; limits_prune' _ '$HERE/../autopilot/config.sh' '$HERE/../autopilot/limits.sh' > '$S/prune.out' 2>&1
mkchange \"\$C\" Draft 0 2
result success 0.5 'Proposal Draft.
AUTOPILOT: DONE'"
tick
expect_code 0
expect_has "OUTCOME advanced propose"
expect_has "TICK 0 phase=window picked=3 step=propose outcome=advanced spent=0.75 "
grep -q 'INFO ledger pruned: 1 line(s)' "$S/prune.out" && ok || bad "no prune between: $(cat "$S/prune.out")"
[ -e "$H/ledger.tsv.pruning" ] && bad "ledger.tsv.pruning left" || ok
tid=$(awk -F '\t' '$2 == "proj" && $4 == "propose" && $5 == "0.500000" { print $7 }' "$H/ledger.tsv")
case "$tid" in "$NOW"-[0-9]*) ok ;; *) bad "the session's ledger line has no tick id: '$tid'" ;; esac

name="the first live tick of a day prunes the ledger after its lock; the next tick that day does not"
fresh github
printf '%s\tproj\tY\tapply\t2\ts\n' $((NOW - 40 * 86400)) >> "$H/ledger.tsv"
printf '%s\tproj\tY\tapply\t1\ts\n' $((NOW - 41 * 86400)) >> "$H/ledger.tsv"
tick
expect_code 10
expect_has "INFO ledger pruned: 2 line(s) older than 35 days collapsed into 1"
expect_eq "$(cat "$H/ledger.pruned")" 2026-11-16
tick
expect_not "INFO ledger pruned"


# ================================================================== the expiring window (limits.expire, E14)
# xsnap <five_hour used> <seconds to its reset>: a fresh snapshot with seven_day at 10 %
xsnap() {
  printf '{"written":%s,"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":10,"resets_at":%s}}\n' \
    "$((NOW - 60))" "$1" "$((NOW + $2))" "$((NOW + 86400))" > "$S/limits.json"
}
# budget_arg: the --max-budget-usd of the last session
budget_arg() { grep '^ARGS' "$T/claude.calls" 2>/dev/null | tail -n 1 | sed -n 's/.*--max-budget-usd \([0-9.]*\).*/\1/p'; }

name="fit: remaining 3.00, a verify estimate of 2.50, 20 min before the reset → PICK … expire=fit, --max-budget-usd 3.00"
fresh github "limits.expire = fit" "estimate.verify.M = 2.50"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 2 2
spend 97; xsnap 10 1200
tick
expect_code 0
expect_has 'INFO limits: $3.00 may be spent (expiring window: resets 12:20, factor 1.0)'
expect_has "PICK 2 verify est=2.50 remaining=3.00 size=M type=feature autonomy=spec max_size=M expire=fit"
expect_has "OUTCOME advanced verify"
expect_eq "$(budget_arg)" 3.00
grep -q "proj PICK 2 verify .* expire=fit$" "$H/ticks.log" && ok || bad "the PICK line with expire=fit not in ticks.log"
[ -e "$H/expire.used" ] && bad "fit wrote the step allowance's marker" || ok

name="fit: 40 min before the reset → SKIP … × 1.3, exit 12"
fresh github "limits.expire = fit" "estimate.verify.M = 2.50"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 2 2
spend 97; xsnap 10 2400
tick
expect_code 12
expect_has "SKIP 2 verify est=2.50 × 1.3 > remaining=3.00"
expect_has 'INFO limits: $3.00 may be spent'
expect_not "expiring window"
expect_eq "$(calls)" 0

name="off (the default): 20 min before the reset → SKIP … × 1.3, no expire="
fresh github "estimate.verify.M = 2.50"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 2 2
spend 97; xsnap 10 1200
tick
expect_code 12
expect_has "SKIP 2 verify est=2.50 × 1.3 > remaining=3.00"
expect_not "expire="

name="fit: the per-step cap holds — budget.per_step_usd 2 → --max-budget-usd 2.00"
fresh github "limits.expire = fit" "budget.per_step_usd = 2" "estimate.verify.M = 2.50"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 2 2
spend 97; xsnap 10 1200
tick
expect_code 0
expect_has "expire=fit"
expect_eq "$(budget_arg)" 2.00

name="fit: REGENT_BUDGET_WEEKLY_USD caps the session — 2.60 left of it → --max-budget-usd 2.60"
fresh github "limits.expire = fit" "estimate.verify.M = 2.50"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 2 2
xsnap 10 1200
tick REGENT_BUDGET_WEEKLY_USD=2.60
expect_code 0
expect_has "PICK 2 verify est=2.50 remaining=2.60"
expect_eq "$(budget_arg)" 2.60

name="step at 90 %: one step past the five-hour stop, the marker names this reset; the next tick in the window exits 12"
fresh github "limits.expire = step"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 2
xsnap 90 1200
tick
expect_code 0
expect_has 'INFO limits: $100.00 may be spent (expiring window: resets 12:20, factor 1.0, one step past the five-hour stop)'
expect_has "PICK 2 apply est=3.00 remaining=100.00 size=M type=feature autonomy=spec max_size=M expire=step"
expect_has "INFO expire: the extra step past the five-hour stop, for the reset at 2026-11-16 12:20"
expect_has "OUTCOME advanced apply"
expect_eq "$(cut -f1 "$H/expire.used")" "$((NOW + 1200))"
case "$(cut -f2 "$H/expire.used")" in "$NOW"-[0-9]*) ok ;; *) bad "the marker's tick id: $(cat "$H/expire.used")" ;; esac
expect_eq "$(budget_arg)" 8.00
tick
expect_code 12
expect_has "SKIP 2 verify est=3.00 × 1.3 > remaining=0.00"
expect_has "INFO limits: five-hour — no step until 2026-11-16 12:20"
expect_eq "$(calls)" 1

name="step: the next reset opens the allowance again"
NOW0=$NOW; NOW=$((NOW + 1300))
xsnap 90 1200
tick
expect_code 0
expect_has "PICK 2 verify est=3.00"
expect_has "expire=step"
expect_eq "$(cut -f1 "$H/expire.used")" "$((NOW + 1200))"
NOW=$NOW0

name="step: per_task left 1.00 caps the extra step's --max-budget-usd at 1.00"
fresh github "limits.expire = step"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 2
printf '%s\tproj\t2\tpropose\t19\ts\t-\n' "$((NOW - 7200))" >> "$H/ledger.tsv"
xsnap 90 1200
tick
# the session spends the whole 1.00 it may: the issue reaches budget.per_task_usd and fails (the cap held)
expect_code 3
expect_has "OUTCOME failed apply"
expect_has "expire=step"
expect_has 'INFO budget: $1.00 (per_step $8, remaining $81.00: ok, task left $1.00)'
expect_eq "$(budget_arg)" 1.00

name="step: the per-step cap and the five-hour budget hold for the extra step"
fresh github "limits.expire = step" "budget.per_step_usd = 2"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 2
xsnap 90 1200
tick
expect_code 0
expect_has "expire=step"
expect_eq "$(budget_arg)" 2.00
fresh github "limits.expire = step"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 2
spend 98.25; xsnap 90 1200
tick
expect_code 0
expect_has "PICK 2 apply est=1.50 remaining=1.75"
expect_has "expire=step"
expect_eq "$(budget_arg)" 1.75
name="step: REGENT_BUDGET_FIVE_HOUR_USD caps the extra step; at 0 left nothing runs"
fresh github "limits.expire = step"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 1 2
xsnap 90 1200
tick REGENT_BUDGET_FIVE_HOUR_USD=1.60
expect_code 0
expect_eq "$(budget_arg)" 1.60
rm -f "$T/claude.calls"
spend 1.60
tick REGENT_BUDGET_FIVE_HOUR_USD=1.60
expect_code 12
expect_eq "$(calls)" 0

name="step: outside the window phase (schedule.outside = reduced) → no extra step, exit 12"
fresh github "limits.expire = step" "schedule.window = 22:00-07:00" "schedule.outside = reduced"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 2
xsnap 90 1200
tick
expect_code 12
expect_has "phase=outside"
expect_has "INFO limits: five-hour"
[ -e "$H/expire.used" ] && bad "marker written outside the window phase" || ok

name="step by hand: autopilot.sh step never passes the five-hour stop (REGENT_AUTOPILOT_EXPIRE dropped)"
fresh github "limits.expire = step"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 2
xsnap 90 1200
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
  REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_EXPIRE=1 REGENT_AUTOPILOT_TICK="$NOW-1" \
  REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" "$BASH" "$AP" step 2 2-in-flight 2>&1); code=$?
expect_code 12
expect_has "INFO limits: five-hour — no session"
expect_eq "$(calls)" 0

# ================================================================== the expiring weekly window (limits.weekly_expire)
# wsnap <seven_day used>: a fresh snapshot, the weekly reset 60 min ahead
wsnap() {
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}\n' \
    "$((NOW - 60))" "$((NOW + 10800))" "$1" "$((NOW + 3600))" > "$S/limits.json"
}
name="weekly step at 96 %: a step per tick while below weekly_expire_stop, no marker"
fresh github "limits.weekly_stop = 95" "limits.weekly_expire = step"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 2
wsnap 96
tick
expect_code 0
expect_has "PICK 2 apply est=3.00 remaining=100.00 size=M type=feature autonomy=spec max_size=M weekly_expire=step"
expect_has "OUTCOME advanced apply"
wsnap 98
tick
expect_code 0
expect_has "PICK 2 verify"
expect_has "weekly_expire=step"
expect_eq "$(calls)" 2
[ -e "$H/expire.used" ] && bad "the weekly window wrote the five-hour marker" || ok

name="weekly step at 99 % → exit 12, no session"
fresh github "limits.weekly_stop = 95" "limits.weekly_expire = step"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 2
wsnap 99
tick
expect_code 12
expect_has "INFO limits: weekly"
expect_eq "$(calls)" 0

name="weekly step by hand: autopilot.sh step stops at limits.weekly_stop"
wsnap 96
out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
  REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_EXPIRE=1 REGENT_AUTOPILOT_TICK="$NOW-1" \
  REGENT_TRACKER_TOKEN=tok-SECRET FAKE_STATE="$STATE" FAKE_LOG="$LOG" "$BASH" "$AP" step 2 2-in-flight 2>&1); code=$?
expect_code 12
expect_has "INFO limits: weekly — no session"
expect_eq "$(calls)" 0

# ================================================================== model routing (E15)
name="routing: an S pick → PICK … model=sonnet; select_run passes --size S (the session runs on model.S, not model.M)"
fresh github "model.S = sonnet" "model.M = haiku"
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Add ping"
tick
expect_code 0
expect_has "PICK 1 propose est=2.00 remaining=100.00 size=S type=feature autonomy=spec max_size=M model=sonnet"
expect_has "(max \$8.00, model sonnet by model.S, effort default by -)"
grep '^ARGS' "$T/claude.calls" | tail -n 1 | grep -qF -- '--model sonnet' && ok || { out=$(cat "$T/claude.calls"); bad "the session is not on --model sonnet"; }
grep -q "proj PICK 1 propose .* max_size=M model=sonnet$" "$H/ticks.log" && ok || bad "the PICK line with model=sonnet not in ticks.log"

name="routing: no route → no model= or effort= field, no --model"
fresh github
issue 1 alice regent,size:S 2026-11-10T10:00:00Z "Add ping"
tick
expect_code 0
expect_has "PICK 1 propose est=2.00 remaining=100.00 size=S type=feature autonomy=spec max_size=M"
expect_not "model="
expect_not "effort="
grep '^ARGS' "$T/claude.calls" | grep -qE -- '--model|--effort' && bad "a flag without a route" || ok

name="routing: an effort route alone → effort= only; a runner step's PICK line carries none"
fresh github "effort.verify = high"
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 2 2
tick
expect_code 0
expect_has "PICK 2 verify est=3.00 remaining=100.00 size=M type=feature autonomy=spec max_size=M effort=high"
expect_not "model="
grep '^ARGS' "$T/claude.calls" | tail -n 1 | grep -qF -- '--effort high' && ok || bad "the session is not on --effort high"
tick
expect_has "PICK 2 deliver est=0.00"
expect_not "effort=high"

# ================================================================== what waits for a person (attention.sh)
HF() { ls "$H"/proj-*/human.tsv 2>/dev/null | head -n 1; }
hrow() { awk -F '\t' -v k="$1" -v key="$2" '$1 == k && $2 == key' "$(HF)" 2>/dev/null; }
hhead() { head -n 1 "$(HF)" 2>/dev/null; }

name="human.tsv: a park writes its row at once (step, since, the reason of the report, the to-do, the https link, the title); the header says the queue is not idle"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario nh 'result success 0.3 "Challenge done.

## NEEDS HUMAN
1. Who may ping? — recommended: everyone

AUTOPILOT: NEEDS HUMAN"'
tick
expect_code 3
expect_eq "$(hrow needs-human 1 | cut -f1-3,4 | sed "s/$NOW/NOW/")" "needs-human${TAB}1${TAB}propose${TAB}NOW"
expect_eq "$(hrow needs-human 1 | cut -f5-8)" "Who may ping? — recommended: everyone${TAB}answer in a comment on the issue, then remove \`regent-needs-human\`${TAB}https://github.com/acme/app/issues/1${TAB}Add ping"
expect_eq "$(hhead | cut -f1,2,5)" "#regent-human${TAB}1${TAB}0"

name="human.tsv: the next tick (nothing else to run) keeps the row (since, reason) and sets idle = 1; the tracker is read once per tick, never written for it"
w0=$(writes)
tick
expect_code 10
expect_eq "$(hrow needs-human 1 | cut -f3,5)" "propose${TAB}Who may ping? — recommended: everyone"
expect_eq "$(hhead | cut -f1,2,5)" "#regent-human${TAB}1${TAB}1"
expect_eq "$(writes)" "$w0"

name="human.tsv: a person removes regent-needs-human — the row goes, the stale regent-why label is removed in the tracker, idle is 0, the work goes on"
person_comment 1 alice "Everyone may ping."
person_label 1 -regent-needs-human
SC=""
tick
expect_code 0
[ -z "$(hrow needs-human 1)" ] && ok || bad "the row of an answered issue stays: $(cat "$(HF)")"
expect_eq "$(labels_of 1)" "regent,regent-working"
expect_log "CALL DELETE https://api.github.com/repos/acme/app/issues/1/labels/regent-why%3Aquestion"

name="regent-why: a park by denied tools gets regent-why:tools; the old category label of the issue is replaced in the same label call"
fresh github
issue 1 alice regent,regent-why:question 2026-11-10T10:00:00Z "Add ping"
scenario den 'jq -cn "{type: \"result\", subtype: \"success\", is_error: false, total_cost_usd: 0.1, session_id: \"s\", result: \"x\", errors: [], permission_denials: [{tool_name: \"Bash\", tool_input: {command: \"rm -rf /tmp/x\"}}]}"'
tick
expect_code 3
expect_has "OUTCOME needs-human propose"
expect_eq "$(labels_of 1)" "regent,regent-needs-human,regent-why:tools"
lastc 1 | head -n 1 | grep -qF '**Regent autopilot needs you** — propose needed tools outside allowed_tools' && ok || bad "headline: $(lastc 1 | head -n 1)"
lastc 1 | head -n 1 | grep -qF '**To do:** add the denied tools to allowed_tools in ' && ok || bad "headline to-do: $(lastc 1 | head -n 1)"
lastc 1 | sed -n 2p | grep -q '^$' && ok || bad "no blank line after the headline"
lastc 1 | sed -n 3p | grep -q '^Regent autopilot: needs a person (`propose`' && ok || bad "the old first line is not the third line: $(lastc 1 | sed -n 3p)"

name="regent-why: the category of a park rule is rule, of the rework cap rework"
fresh github
issue 2 alice regent,regent-working 2026-11-10T10:00:00Z "In flight"
inflight 2-in-flight Approved 0 1
scenario dep 'sed -i.bak "s/^- \[ \] T-/- [x] T-/" "ai/changes/$C/tasks.md"; rm -f "ai/changes/$C/tasks.md.bak"
printf "{ \"dependencies\": { \"evil-pkg\": \"6.6.6\" } }\n" > src/package.json; git add src/package.json
git commit -qam "feat: T-01"; result success 1.0 "Tasks done.
AUTOPILOT: DONE"'
tick
expect_eq "$(labels_of 2)" "regent,regent-needs-human,regent-why:rule"

name="human.tsv: a listed issue parked on another host or by a person is a row without a step, the reason from the local report else -; failed rows count; a Draft waiting for approval is a row; review is informational"
fresh github
issue 1 alice regent,regent-needs-human 2026-11-10T10:00:00Z "Parked elsewhere"
issue 2 alice regent,regent-failed 2026-11-10T10:00:00Z "Failed one"
issue 3 alice regent,regent-spec-review 2026-11-10T10:00:00Z "Draft one"
issue 4 alice regent,regent-review 2026-11-10T10:00:00Z "In review"
issue 5 mallory regent,regent-needs-human 2026-11-10T10:00:00Z "Foreign"
tick
expect_code 10
expect_eq "$(awk -F '\t' 'NR > 1 { print $1 ":" $2 ":" $3 }' "$(HF)" | tr '\n' ' ')" "needs-human:1:- failed:2:- approve:3:- review:4:- "
expect_eq "$(hrow needs-human 1 | cut -f5)" "-"
expect_eq "$(hhead | cut -f5)" "1"

name="human.tsv: blocked issues are rows (blocked, blocked-unknown); outside the window the rows are refreshed from the list the gate read, idle is not touched"
fresh gitlab
issue 1 alice regent 2026-11-10T10:00:00Z "Waits"
jq '(.issues[0].body) = "Blocked by: #9"' "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
issue 9 alice regent,regent-needs-human 2026-11-10T10:00:00Z "The blocker"
tick
expect_eq "$(awk -F '\t' 'NR > 1 { print $1 ":" $2 }' "$(HF)" | sort | tr '\n' ' ')" "blocked:1 needs-human:9 "
expect_eq "$(hrow blocked 1 | cut -f5)" "blocked by 9"
person_label 9 -regent-needs-human

sed -i.bak "s/^schedule.window = .*/schedule.window = 03:00-04:00/" "$P/ai/autopilot.conf"; rm -f "$P/ai/autopilot.conf.bak"
tick
expect_code 11
expect_has "outside the window"
[ -z "$(hrow needs-human 9)" ] && ok || bad "outside the window the list was not read for human.tsv"

name="human.tsv: outside the window a new opted-in issue (no Regent state, no row) ends the idle state"
fresh github
issue 1 alice regent,regent-needs-human 2026-11-10T10:00:00Z "Parked"
tick
expect_code 10
expect_eq "$(hhead | cut -f5)" "1"
issue 2 alice regent 2026-11-11T10:00:00Z "A new one"
sed -i.bak "s/^schedule.window = .*/schedule.window = 03:00-04:00/" "$P/ai/autopilot.conf"; rm -f "$P/ai/autopilot.conf.bak"
tick
expect_code 11
expect_eq "$(hhead | cut -f5)" "0"

name="human.tsv: outside the window an issue with regent-skip is no new work — idle stays"
fresh github
issue 1 alice regent,regent-needs-human 2026-11-10T10:00:00Z "Parked"
tick
issue 2 alice regent,regent-skip 2026-11-11T10:00:00Z "Kept out"
sed -i.bak "s/^schedule.window = .*/schedule.window = 03:00-04:00/" "$P/ai/autopilot.conf"; rm -f "$P/ai/autopilot.conf.bak"
tick
expect_code 11
expect_eq "$(hhead | cut -f5)" "1"

name="human.tsv: not written in shadow mode"
fresh github "mode = shadow"
issue 1 alice regent,regent-needs-human 2026-11-10T10:00:00Z "Parked"
tick
[ -z "$(HF)" ] && ok || bad "human.tsv written in shadow mode"

# ================================================================== the notification of a new park (notify.sh)
# nlog: what the command was called with — one line per call, its five arguments: key, step, kind, reason, url
NSC='result success 0.3 "Challenge done.

## NEEDS HUMAN
1. Who may ping? — recommended: everyone

AUTOPILOT: NEEDS HUMAN"'
ncmd() { printf 'printf "%%s|%%s|%%s|%%s|%%s\\n" "$@" >> %s/notify.log' "$S"; }
nlog() { cat "$S/notify.log" 2>/dev/null; }
ncount() { printf '%s' "$(nlog | wc -l | tr -d ' ')"; }

name="notify: a park runs notify.command once (key, step, kind, reason, url as arguments) and logs NOTIFY … ok"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario nh "$NSC"
tick REGENT_NOTIFY_COMMAND="$(ncmd)"
expect_code 3
expect_has "OUTCOME needs-human propose"
expect_eq "$(nlog)" "1|propose|needs-human|Who may ping? — recommended: everyone|https://github.com/acme/app/issues/1"
expect_eq "$(grep -c ' NOTIFY 1 needs-human ok$' "$H/ticks.log")" 1
expect_not "WARN  notify.command"

name="notify: the next tick finds the issue still parked — no second notification"
tick REGENT_NOTIFY_COMMAND="$(ncmd)"
expect_code 10
expect_eq "$(ncount)" 1
expect_eq "$(grep -c ' NOTIFY ' "$H/ticks.log")" 1

name="notify: the label removed, the issue parks again — it notifies again"
person_comment 1 alice "Everyone may ping."
person_label 1 -regent-needs-human
tick REGENT_NOTIFY_COMMAND="$(ncmd)"
expect_code 3
expect_eq "$(labels_of 1)" "regent,regent-needs-human,regent-why:question"
expect_eq "$(ncount)" 2
expect_eq "$(grep -c ' NOTIFY 1 needs-human ok$' "$H/ticks.log")" 2

name="notify: a park first seen in the tracker's list (another host, a person) is not announced"
fresh github
issue 1 alice regent,regent-needs-human 2026-11-10T10:00:00Z "Parked elsewhere"
issue 2 alice regent,regent-failed 2026-11-10T10:00:00Z "Failed elsewhere"
tick REGENT_NOTIFY_COMMAND="$(ncmd)"
expect_code 10
expect_eq "$(ncount)" 0
expect_eq "$(cat "$H/ticks.log" 2>/dev/null | grep -c ' NOTIFY ')" 0
tick REGENT_NOTIFY_COMMAND="$(ncmd)"
expect_eq "$(ncount)" 0

name="notify: a failing command is a WARN and a log line; the park and the exit code stand"
fresh github
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario nh "$NSC"
tick REGENT_NOTIFY_COMMAND="exit 4"
expect_code 3
expect_has "WARN  notify.command failed for 1 (exit 4)"
expect_has "OUTCOME needs-human propose"
expect_eq "$(grep -c ' NOTIFY 1 needs-human failed exit=4$' "$H/ticks.log")" 1
expect_eq "$(labels_of 1)" "regent,regent-needs-human,regent-why:question"

name="notify: notify.command of the conf works the same; the environment's REGENT_NOTIFY_COMMAND wins over it"
fresh github "notify.command = exit 9"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario nh "$NSC"
tick
expect_has "WARN  notify.command failed for 1 (exit 9)"
fresh github "notify.command = exit 9"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario nh "$NSC"
tick REGENT_NOTIFY_COMMAND="$(ncmd)"
expect_eq "$(ncount)" 1
expect_not "WARN  notify.command"

name="notify: shadow mode — no notification"
fresh github "mode = shadow"
issue 1 alice regent,regent-needs-human 2026-11-10T10:00:00Z "Parked"
tick REGENT_NOTIFY_COMMAND="$(ncmd)"
expect_eq "$(ncount)" 0
expect_eq "$(cat "$H/ticks.log" 2>/dev/null | grep -c ' NOTIFY ')" 0

# ================================================================== the project's board (step.sh board_build)
# the fixture has no ai/docs/ above, so no other case builds a board
name="the board: built while the session runs, with the worktree's change, and once more after the lock is gone"
fresh github
mkdir -p "$P/ai/docs"
issue 1 alice regent 2026-11-10T10:00:00Z "Add ping"
scenario board "mkchange \"\$C\" Approved 0 2
i=0; while [ \$i -lt 40 ] && ! cat '$S'/boards/*/data.js 2>/dev/null | grep -q '1-add-ping'; do sleep 0.5; i=\$((i + 1)); done
cat '$S'/boards/*/data.js > '$S/board.during' 2>/dev/null
result success 0.1 'AUTOPILOT: DONE'"
tick REGENT_BOARDS="$S/boards" REGENT_AUTOPILOT_STOP_POLL=1 REGENT_AUTOPILOT_BOARD_EVERY=1
expect_code 0
expect_has "OUTCOME advanced propose"
expect_not "Board:"
grep -q '"lock":\["' "$S/board.during" 2>/dev/null && ok || bad "during the session: no board with the running tick"
grep -q '1-add-ping' "$S/board.during" 2>/dev/null && ok || bad "during the session: the worktree's change is not on the board"
grep -q '"lock":null' "$S"/boards/*/data.js 2>/dev/null && ok || bad "after the tick: the board still shows a running tick"
grep -q '1-add-ping' "$S"/boards/*/data.js 2>/dev/null && ok || bad "after the tick: the change is not on the board"
expect_eq "$(ls -d "$S"/boards/*/data.js 2>/dev/null | wc -l | tr -d ' ')" 1
[ ! -e "$(ls -d "$H"/proj-*/ | head -n 1)lock" ] && ok || bad "the tick's lock is still there"

name="the board: a tick with nothing to do refreshes it too"
fresh github
mkdir -p "$P/ai/docs"
tick REGENT_BOARDS="$S/boards"
expect_code 10
grep -q '"lock":null' "$S"/boards/*/data.js 2>/dev/null && ok || bad "no board after an idle tick"

name="the board: REGENT_DASHBOARD=0, the dashboard option off, shadow mode → none; the kill switch → the board shows it"
for v in REGENT_DASHBOARD=0 CLAUDE_PLUGIN_OPTION_DASHBOARD=false; do
  fresh github; mkdir -p "$P/ai/docs"
  tick REGENT_BOARDS="$S/boards" "$v"
  expect_code 10
  [ ! -e "$S/boards" ] && ok || bad "$v: a board was built"
done
fresh github; mkdir -p "$P/ai/docs"; echo 'mode = shadow' >> "$P/ai/autopilot.conf"
tick REGENT_BOARDS="$S/boards"
expect_code 10
[ ! -e "$S/boards" ] && ok || bad "shadow mode: a board was built"
fresh github; mkdir -p "$P/ai/docs" "$H"; : > "$H/STOP"
tick REGENT_BOARDS="$S/boards"
expect_code 11
grep -q "\"stop\":\"" "$S"/boards/*/data.js 2>/dev/null && ok || bad "kill switch: no board showing the stop"

name="the board: a build that fails changes neither the outcome nor the exit code"
fresh github; mkdir -p "$P/ai/docs"; : > "$S/boards-file"
tick REGENT_BOARDS="$S/boards-file"
expect_code 10
expect_has "TICK 10 "

echo "autopilot-tick.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
