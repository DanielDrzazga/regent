#!/usr/bin/env bash
# Tests for autopilot staying current with the base branch (docs/autopilot.md#staying-current): a clean merge before a
# step, a merge that makes the verdict stale (→ verify), a REQ number collision renumbered, a conflict with
# conflicts = park and = session, sync_base = off, a person's push fast-forwarded, an issue in review whose MR is not
# mergeable (sync candidate, released back to review), one that is up to date, shadow mode; a sync redelivery continues
# the stored audit log (E16: the MR keeps its block, the old checksum still verifies).
# A stateful fake `curl` first on PATH serves a GitLab tracker with merge requests from a JSON state file; a local
# bare repo is origin; a fake `claude` applies, verifies and resolves conflicts like a session would. No network, no
# real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-sync.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-sync-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-sync.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC LC_ALL=C
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"
TAB=$(printf '\t')

# ------------------------------------------------------------------ fake tracker (curl)
# State $FAKE_STATE: {clock, issues: [{key, title, body, author, labels, created, state}], comments: [{key, author,
# created, body}], mrs: [{num, source, target, title, body, draft, state, ci, mergeable}]}. Log: `CALL <method> <url>`.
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
qp() { printf '&%s&' "$query" | sed -n "s/.*&$1=\([^&]*\)&.*/\1/p" | sed -e 's/%2F/\//g' -e 's/%3A/:/g'; }
page=$(qp page); [ -n "$page" ] || page=1
st=$(qp state)
upd() { jq "$@" "$S" > "$S.tmp" && mv "$S.tmp" "$S"; }
tick_clock() { upd '.clock += 1'; jq -r '1794830400 + .clock | todate' "$S"; }
status=200; body=""
GL='https://git\.example\.com/api/v4/projects/acme%2Fapp'
if [ "$method" = GET ] && [[ $path =~ ^$GL/issues$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq '[.issues[] | select(.state == "open") | {iid: (.key | tonumber), state: "opened", title, description: .body,
              author: {username: .author}, created_at: .created, labels}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '.issues[] | select(.key == $k) | {iid: (.key | tonumber), title, description: .body}' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^$GL/issues/([0-9]+)/notes$ ]]; then
  if [ "$page" -gt 1 ]; then body='[]'; else
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {author: {username: .author}, created_at: .created, body, system: false}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GL/labels/ ]]; then body='{"name":"x"}'
elif [ "$method" = GET ] && [[ $path =~ ^$GL/labels$ ]]; then body='[]'   # no status label (status.*: labels only)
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
  body=$(jq --arg s "$src" --arg st "$st" '[.mrs[] | select($st == "all" or ($st == "merged" and .state == "merged") or ($st != "merged" and .state == "open"))
          | select($s == "" or .source == $s)
          | {iid: .num, source_branch: .source, target_branch: .target, title, description: .body, draft, merged_at,
             state: (if .state == "open" then "opened" else .state end),
             web_url: "https://git.example.com/acme/app/-/merge_requests/\(.num)"}]' "$S"); fi
elif [ "$method" = GET ] && [[ $path =~ ^$GL/merge_requests/([0-9]+)$ ]]; then
  body=$(jq --argjson n "${BASH_REMATCH[1]}" '.mrs[] | select(.num == $n) | {iid: .num, title, state: (if .state == "open" then "opened" else .state end),
          head_pipeline: (if (.ci // "none") == "none" then null else {id: .num, status: .ci} end), has_conflicts: false,
          merge_status: (if (.mergeable // "yes") == "no" then "cannot_be_merged" else "can_be_merged" end),
          web_url: "https://git.example.com/acme/app/-/merge_requests/\(.num)"}' "$S")
elif [ "$method" = PUT ] && [[ $path =~ ^$GL/merge_requests/([0-9]+)$ ]]; then
  n=${BASH_REMATCH[1]}
  upd --argjson n "$n" --slurpfile d "$data" '(.mrs[] | select(.num == $n)) |= (. + ({title: $d[0].title, body: $d[0].description,
        target: $d[0].target_branch} | with_entries(select(.value != null))))'
  body=$(jq -n --argjson n "$n" '{iid: $n, web_url: "https://git.example.com/acme/app/-/merge_requests/\($n)"}')
elif [ "$method" = POST ] && [[ $path =~ ^$GL/merge_requests$ ]]; then
  upd --slurpfile d "$data" '.mrs += [{num: (.mrs | length + 1), source: $d[0].source_branch, target: $d[0].target_branch,
        title: $d[0].title, body: $d[0].description, draft: false, state: "open", ci: "none"}]'
  body=$(jq '.mrs[-1] | {iid: .num, web_url: "https://git.example.com/acme/app/-/merge_requests/\(.num)"}' "$S")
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
# lib.sh: mkchange <change> <Status> <done> <total>, verification <change> <PASS|FAIL> (both commit)
cat > "$T/lib.sh" <<'EOF'
mkchange() {
  local c=$1 st=$2 d=$3 n=$4 i box dir
  dir="ai/changes/$c"
  mkdir -p "$dir/specs" src
  printf '# Proposal: %s\n\n## Metadata\n\n| Field | Value |\n|-------|-------|\n| Type | feature |\n| Status | %s |\n\n## Solution\n\n### Summary\nA ping endpoint.\n\n## Decisions and assumptions\n\n| Date | Type | Issue | Resolution |\n|------|------|-------|------------|\n' "$c" "$st" > "$dir/proposal.md"
  printf '# Design: %s\n\n### Affected Files\n\n| Layer | Changes | Files |\n|-------|---------|-------|\n| Domain | demo | `src/a.ts` |\n' "$c" > "$dir/design.md"
  printf '# Spec: demo — Delta for %s\n\n## ADDED\n\n### REQ-001: Demo\n\n**Acceptance Criteria:**\n- [ ] AC-1: ping answers pong\n' "$c" > "$dir/specs/demo.md"
  { printf '# Tasks: %s\n\n## Implementation\n' "$c"
    i=1
    while [ "$i" -le "$n" ]; do
      box=' '; [ "$i" -le "$d" ] && box=x
      printf -- '- [%s] T-0%s: [BE] step %s — REQ-001/AC-1 — files: src/a.ts — verification: test REQ-001/AC-1\n' "$box" "$i" "$i"
      i=$((i + 1))
    done
    printf -- '\n---\nTotal: %s tasks | Size: M\n' "$n"; } > "$dir/tasks.md"
  git add -f "$dir/proposal.md" "$dir/design.md" "$dir/specs/demo.md" "$dir/tasks.md" >/dev/null
  git commit -q -m "docs: change $c $st $d/$n" >/dev/null
}
verification() {
  printf '# Verification: %s\n\nVerdict: %s\nDate: 2026-11-16\nCommit HEAD: %s\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 6 | Security Review | ✅ |\n' "$1" "$2" "$(git rev-parse HEAD)" > "ai/changes/$1/verification.md"
  git add -f "ai/changes/$1/verification.md" >/dev/null
  git commit -q -m "docs: verify $1" >/dev/null
}
# archive_change <change>: what /regent:archive does to the tree (archive = in-mr): the delta merged into
# ai/specs/demo.md with a History row, the change moved to ai/changes/archive/ (the caller commits)
archive_change() {
  local c=$1
  mkdir -p ai/specs ai/changes/archive
  { if [ -f ai/specs/demo.md ]; then cat ai/specs/demo.md; else printf '# Spec: demo\n'; fi
    printf '\n'; sed -n '/^### REQ-/,$p' "ai/changes/$c/specs/demo.md"
    printf '\n## History\n\n| Date | Change | Type | Description |\n|------|--------|------|-------------|\n| 2026-11-16 | %s | feature | A ping endpoint. |\n' "$c"
  } > ai/specs/demo.md.new && mv ai/specs/demo.md.new ai/specs/demo.md
  git mv "ai/changes/$c" "ai/changes/archive/2026-11-16-$c"
  git add -f ai/specs/demo.md
}
EOF

# The fake claude: apply checks the next open task off, verify writes a PASS, a conflict prompt resolves each
# conflicted file to `export const a = 23;` and commits the merge. $FAKE_SCENARIO (a file), when set and present,
# replaces that behavior.
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
echo "ARGS $*" >> "$FAKE_T/claude.calls"
echo "ENV step=${REGENT_AUTOPILOT_STEP:-unset} change=${REGENT_AUTOPILOT_CHANGE:-unset}" >> "$FAKE_T/claude.calls"
. "$FAKE_T/lib.sh"
P2=$2
C=$(printf '%s' "$P2" | awk '{ print $2 }')
result() {
  jq -cn --arg s "$1" --argjson c "$2" --arg t "$3" '{type: "result", subtype: $s, is_error: ($s != "success"),
    total_cost_usd: $c, session_id: "sess", result: $t, errors: [], permission_denials: []}'
}
echo '{"type":"system","subtype":"init"}'
if [ -n "${FAKE_SCENARIO:-}" ] && [ -f "$FAKE_SCENARIO" ]; then . "$FAKE_SCENARIO"; exit 0; fi
case "$P2" in
  "Unattended: resolve the merge conflicts"*)
    for f in $(git diff --name-only --diff-filter=U); do echo 'export const a = 23;' > "$f"; git add -- "$f"; done
    git commit -q --no-edit >/dev/null
    result success 0.5 "Resolved.
AUTOPILOT: DONE" ;;
  "/regent:apply "*)
    t="ai/changes/$C/tasks.md"
    n=$(grep -n '^- \[ \] T-' "$t" | head -n 1 | cut -d: -f1)
    sed -i.bak "${n}s/^- \[ \] T-/- [x] T-/" "$t"; rm -f "$t.bak"
    echo "// task $n" >> src/a.ts
    git add -f "$t" src/a.ts && git commit -qm "feat: task of $C" >/dev/null
    result success 1.0 "Task done.
AUTOPILOT: DONE" ;;
  "/regent:verify "*)
    # one tool call through the audit log, as the hook would append it (E16: a sync continues the stored log)
    [ -z "${REGENT_AUTOPILOT_AUDIT:-}" ] || printf '%s\n' '{"ts":"2026-11-16T12:00:00Z","step":"verify","session_id":"v1","agent":"main","tool":"Bash","input":"make check","ok":true}' >> "$REGENT_AUTOPILOT_AUDIT"
    verification "$C" PASS
    result success 0.8 "Verdict PASS.
AUTOPILOT: DONE" ;;
  "/regent:archive "*)
    archive_change "$C"
    git commit -q -m "chore: archive $C" -- ai/specs/demo.md "ai/changes/$C" "ai/changes/archive/2026-11-16-$C"
    result success 1.0 "## Retrospective
NO FINDINGS

AUTOPILOT: DONE" ;;
  *) result success 0.001 "ok" ;;
esac
EOF
chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
# fresh [config lines…]: a new origin, project (GitLab tracker), autopilot home, tracker state
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"; SC=""
  : > "$LOG"; rm -f "$T/claude.calls"
  printf '{"clock":0,"issues":[],"comments":[],"mrs":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  git -C "$S/origin.git" config receive.advertisePushOptions true
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/ai/docs" "$P/src"; echo "# Architecture" > "$P/ai/docs/architecture.md"; echo demo > "$P/README.md"
  printf 'export const a = 1;\n\nexport const z = 0;\n' > "$P/src/a.ts"
  git -C "$P" add -f README.md ai/docs/architecture.md src/a.ts; git -C "$P" commit -q -m init; git -C "$P" push -q origin master 2>/dev/null
  set -- "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = acme/app" "$@"
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "autonomy = mr" "schedule.window = 00:00-00:00" "allowed_authors = alice,bob" \
      "budget.five_hour_usd = 100" "budget.per_task_usd = 50" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/ai/autopilot.conf"
  WTROOT="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)/wt"
  mkdir -p "$H"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
}
SN=0
jqs() { jq "$@" "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; }
comment() {
  jqs --arg k "$1" --arg a "$2" --arg b "$3" '.clock += 1 | .comments += [{key: $k, author: $a, created: (1794830400 + .clock | todate), body: $b}]'
}
# branch <key> <done> <total> [PASS] [a.ts line 1]: branch regent/<key>-add-ping from master with the change (Approved,
# <done>/<total> tasks, a PASS verdict when asked; src/a.ts's first line changed when given), pushed
branch() {
  local c="$1-add-ping"
  git -C "$P" worktree add -q -b "regent/$c" "$S/tmpwt" master 2>/dev/null
  ( cd "$S/tmpwt" && . "$T/lib.sh"
    if [ -n "${5:-}" ]; then sed -i.bak "1s/.*/$5/" src/a.ts && rm -f src/a.ts.bak && git add src/a.ts && git commit -q -m "feat: a" >/dev/null; fi
    mkchange "$c" Approved "$2" "$3"
    [ "${4:-}" != PASS ] || verification "$c" PASS )
  git -C "$S/tmpwt" push -q origin "regent/$c" 2>/dev/null
  git -C "$P" worktree remove --force "$S/tmpwt"
}
# inflight <key> <labels>: issue <key> "Add ping" claimed on this host — the worktree made from its pushed branch
inflight() {
  jqs --arg k "$1" --arg l "$2" '.issues += [{key: $k, author: "alice", labels: ($l | split(",")), created: "2026-11-10T10:00:00Z",
        title: "Add ping", body: "Please add ping", state: "open"}]'
  comment "$1" bot "Regent autopilot: started on hostA, branch regent/$1-add-ping"
  fn 'worktree_for '"$1"'-add-ping'
}
# review <key> <mergeable yes|no>: issue <key> delivered — labels regent,regent-review, an open MR, the delivery comment
review() {
  jqs --arg k "$1" '.issues += [{key: $k, author: "alice", labels: ["regent", "regent-review"], created: "2026-11-10T10:00:00Z",
        title: "Add ping", body: "Please add ping", state: "open"}]'
  jqs --arg s "regent/$1-add-ping" --arg m "$2" '.mrs += [{num: (.mrs | length + 1), source: $s, target: "master", title: "Add ping",
        body: "", draft: false, state: "open", ci: "success", mergeable: $m}]'
  comment "$1" bot "Regent autopilot: started on hostA, branch regent/$1-add-ping"
  comment "$1" bot "Regent autopilot: delivered on hostA, branch \`regent/$1-add-ping\` — https://x/1. ≈ \$2.30 in sessions."
}
# base_change <file> <content>: a commit on master, pushed (a person's merge of other work)
base_change() {
  mkdir -p "$P/$(dirname "$1")"; printf '%s\n' "$2" > "$P/$1"
  git -C "$P" add -f "$1"; git -C "$P" commit -q -m "base: $1"; git -C "$P" push -q origin master 2>/dev/null
}
labels_of() { jq -r --arg k "$1" '.issues[] | select(.key == $k) | .labels | sort | join(",")' "$STATE"; }
comments_of() { jq -r --arg k "$1" '.comments[] | select(.key == $k) | .body' "$STATE"; }
scenario() { SC="$S/sc-$1.sh"; printf '%s\n' "$2" > "$SC"; }

tick() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET \
    FAKE_STATE="$STATE" FAKE_LOG="$LOG" FAKE_SCENARIO="$SC" FAKE_T="$T" "$@" "$BASH" "$AP" tick 2>&1)
  code=$?
}
# fn <shell code>: autopilot.sh sourced in the project, the config loaded, then the code
fn() {
  out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '. "$1"; config_load >/dev/null || exit 9; eval "$2"' \
    _ "$AP" "$1" 2>&1)
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
calls() { if [ -f "$T/claude.calls" ]; then grep -c '^ARGS' "$T/claude.calls" | tr -d ' '; else echo 0; fi; }
W="7-add-ping"
wlog() { git -C "$WTROOT/$W" log --format=%s "$@"; }

# ================================================================== in flight: a clean merge
name="clean merge: origin/master merged before the step (commit chore: merge …), the step runs in the same tick"
fresh
branch 7 1 3
inflight 7 regent,regent-working
base_change docs/other.md "other work"
tick
expect_code 0
expect_has "INFO merged origin/master into regent/$W"
expect_has "OUTCOME advanced apply"
wlog -n 3 | grep -qx "chore: merge master into regent/$W" && ok || bad "no merge commit: $(wlog -n 3)"
[ -f "$WTROOT/$W/docs/other.md" ] && ok || bad "the base's file is not in the worktree"
expect_eq "$(calls)" 1
name="clean merge: the next tick finds the branch current — no second merge"
tick
expect_has "OUTCOME advanced apply"
expect_eq "$(wlog | grep -c '^chore: merge')" 1

name="sync_base = off: the base is not merged"
fresh "sync_base = off"
branch 7 1 3
inflight 7 regent,regent-working
base_change docs/other.md "other work"
tick
expect_code 0
expect_has "OUTCOME advanced apply"
expect_not "merged origin/master"
wlog | grep -q '^chore: merge' && bad "a merge with sync_base = off" || ok

# ================================================================== a merge that makes the verdict stale
name="merged-stale: the base changed an Affected File after the PASS — no deliver, the tick ends with sync"
fresh
branch 7 3 3 PASS
inflight 7 regent,regent-working
base_change src/a.ts "$(printf 'export const a = 1;\n\nexport const z = 9;')"
tick
expect_code 0
expect_has "OUTCOME advanced sync"
expect_has "the verdict is stale"
expect_eq "$(calls)" 0
comments_of 7 | tail -n 1 | grep -q '^sync done · ' && ok || bad "comment: $(comments_of 7 | tail -n 1)"
[ -s "$WTROOT/$W/.autopilot/sync-verify" ] && ok || bad "no sync-verify marker"
name="merged-stale: the next tick picks verify, then deliver"
tick
expect_has "PICK 7 verify"
expect_has "OUTCOME advanced verify"
tick
expect_has "OUTCOME deliver deliver"
expect_eq "$(labels_of 7)" "regent,regent-review"

name="merge of a file outside Affected Files with a PASS: the verdict holds — deliver in the same tick"
fresh
branch 7 3 3 PASS
inflight 7 regent,regent-working
base_change docs/other.md "other work"
tick
expect_code 0
expect_has "INFO merged origin/master"
expect_has "OUTCOME deliver deliver"
git -C "$S/origin.git" log --format=%s "regent/$W" | grep -qx "chore: merge master into regent/$W" && ok || bad "the merge not pushed"

# ================================================================== REQ number collision
name="REQ collision: the base's spec took REQ-001 — renumbered to REQ-002 and committed after the merge"
fresh
branch 7 1 3
inflight 7 regent,regent-working
base_change ai/specs/demo.md "$(printf '# Spec: demo\n\n### REQ-001: Other\n\n**Acceptance Criteria:**\n- [ ] AC-1: other answers\n')"
tick
expect_code 0
expect_has "renumbered after the merge: REQ-001 -> REQ-002"
expect_has "OUTCOME advanced apply"
wlog | grep -qx "chore: renumber REQ-001 -> REQ-002 in $W after merging the base" && ok || bad "renumber commit: $(wlog -n 4)"
grep -q '^### REQ-002: Demo' "$WTROOT/$W/ai/changes/$W/specs/demo.md" && ok || bad "delta not renumbered"
grep -q 'REQ-002/AC-1' "$WTROOT/$W/ai/changes/$W/tasks.md" && ok || bad "tasks not renumbered"

# ================================================================== conflicts
name="conflict, conflicts = park: needs-human with the files, the merge aborted, the branch pushed as it was"
fresh
branch 7 1 3 "" "export const a = 2;"
inflight 7 regent,regent-working
base_change src/a.ts "$(printf 'export const a = 3;\n\nexport const z = 0;')"
tick
expect_code 3
expect_has "OUTCOME needs-human sync"
expect_eq "$(calls)" 0
expect_eq "$(labels_of 7)" "regent,regent-needs-human,regent-why:question"
comments_of 7 | grep -q 'conflicts (conflicts = park)' && ok || bad "comment: $(comments_of 7 | tail -n 1)"
comments_of 7 | grep -q '^- `src/a.ts`$' && ok || bad "the file not listed"
expect_eq "$(git -C "$WTROOT/$W" status --porcelain)" ""
git -C "$WTROOT/$W" rev-parse -q --verify MERGE_HEAD >/dev/null && bad "merge still in progress" || ok
name="conflict park: a person merges on origin and removes the label — fast-forwarded, no new conflict"
git -C "$P" worktree add -q "$S/person" "origin/regent/$W" 2>/dev/null
( cd "$S/person" && git merge -q origin/master >/dev/null 2>&1; printf 'export const a = 23;\n\nexport const z = 0;\n' > src/a.ts
  git add src/a.ts && git commit -q --no-edit && git push -q origin "HEAD:refs/heads/regent/$W" 2>/dev/null )
git -C "$P" worktree remove --force "$S/person"
jqs '(.issues[] | select(.key == "7") | .labels) |= map(select(. != "regent-needs-human"))'
tick
expect_code 0
expect_has "fast-forwarded to origin/regent/$W"
expect_has "OUTCOME advanced apply"
expect_not "conflicts in"

name="conflict, conflicts = session: the merge left in progress, a session (profile sync) resolves and commits it"
fresh "conflicts = session"
branch 7 3 3 PASS "export const a = 2;"
inflight 7 regent,regent-working
base_change src/a.ts "$(printf 'export const a = 3;\n\nexport const z = 0;')"
tick
expect_code 0
expect_has "OUTCOME advanced sync"
grep -qF -- "-p Unattended: resolve the merge conflicts with master in src/a.ts, keeping both sides' behavior; run the narrow tests of the touched modules; commit." "$T/claude.calls" \
  && ok || bad "prompt: $(cat "$T/claude.calls")"
grep -q "ENV step=sync change=$W" "$T/claude.calls" && ok || bad "the sync write profile not exported"
expect_eq "$(git -C "$WTROOT/$W" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" 3
expect_eq "$(head -n 1 "$WTROOT/$W/src/a.ts")" "export const a = 23;"
name="conflict session: then verify (the PASS predates the merge), then deliver"
tick
expect_has "PICK 7 verify"
expect_has "the verdict predates the merge of the base branch"
tick
expect_has "OUTCOME deliver deliver"

name="routing (E15): the conflict session takes apply's keys (model.apply), not verify's; the PICK line names it"
fresh "conflicts = session" "model.apply = sonnet" "model.verify = opus" "effort.apply = low"
branch 7 3 3 PASS "export const a = 2;"
inflight 7 regent,regent-working
base_change src/a.ts "$(printf 'export const a = 3;\n\nexport const z = 0;')"
tick
expect_code 0
expect_has "OUTCOME advanced sync"
grep '^ARGS -p Unattended: resolve' "$T/claude.calls" | grep -qF -- '--model sonnet --effort low' && ok || bad "the sync session's route: $(cat "$T/claude.calls")"
expect_has "model sonnet by model.apply, effort low by effort.apply"

name="conflict session writing outside the apply profile: needs-human, not pushed"
fresh "conflicts = session"
branch 7 1 3 "" "export const a = 2;"
inflight 7 regent,regent-working
base_change src/a.ts "$(printf 'export const a = 3;\n\nexport const z = 0;')"
scenario scope 'echo "export const a = 23;" > src/a.ts; mkdir -p .github; echo x > .github/ci.yml; git add src/a.ts .github/ci.yml; git commit -q --no-edit
result success 0.5 "Resolved.
AUTOPILOT: DONE"'
tick
expect_code 3
expect_has "OUTCOME needs-human sync"
comments_of 7 | grep -q '`.github/ci.yml` — protected_paths' && ok || bad "scope violation not named: $(comments_of 7 | tail -n 1)"
comments_of 7 | grep -q '`src/a.ts` —' && bad "the resolved file counted as a violation" || ok
comments_of 7 | grep -q '`README.md`\|`docs/' && bad "the base's files counted" || ok

name="sync_base: conflicts = session leaves the merge in progress; a merge left so (a killed session) is aborted first"
fresh "conflicts = session"
branch 7 1 3 "" "export const a = 2;"
inflight 7 regent,regent-working
base_change src/a.ts "$(printf 'export const a = 3;\n\nexport const z = 0;')"
fn 'worktree_path 7-add-ping; sync_base 7-add-ping; echo "SYNC=$SYNC files=$SYNC_FILES"; git -C "$WT" rev-parse -q --verify MERGE_HEAD >/dev/null && echo in-progress'
expect_has "SYNC=conflict files=src/a.ts"
expect_has "in-progress"
fn 'worktree_path 7-add-ping; sync_base 7-add-ping; echo "SYNC=$SYNC"'
expect_has "a merge left in progress in"
expect_has "SYNC=conflict"

# ================================================================== a branch that diverged from origin's
name="blocked: the local branch and origin's diverged — needs-human, no merge"
fresh
branch 7 1 3
inflight 7 regent,regent-working
git -C "$WTROOT/$W" commit -q --allow-empty -m "local only"
git -C "$P" worktree add -q "$S/person" "origin/regent/$W" 2>/dev/null
( cd "$S/person" && git commit -q --allow-empty -m "remote only" && git push -q origin "HEAD:refs/heads/regent/$W" 2>/dev/null )
git -C "$P" worktree remove --force "$S/person"
base_change docs/other.md "other work"
tick
expect_code 3
expect_has "OUTCOME needs-human sync"
comments_of 7 | grep -q 'diverged' && ok || bad "comment: $(comments_of 7 | tail -n 1)"

# ================================================================== an issue in review
name="review, up to date with the base: skipped by the refs, no MR call"
fresh
branch 7 3 3 PASS
review 7 no
tick
expect_code 10
expect_has "SKIP 7 regent-review (the MR is open) — up to date with master"
grep -q 'merge_requests' "$LOG" && bad "an MR call for a branch that is up to date" || ok

name="review, behind the base but mergeable: skipped after one mr-status"
fresh
branch 7 3 3 PASS
review 7 yes
base_change docs/other.md "other work"
tick
expect_code 10
expect_has "SKIP 7 regent-review (the MR is open) — behind master, MR open mergeable=yes"

name="review, not mergeable, the merge is clean: PICK sync, merged, delivered in the same tick as a release"
fresh
branch 7 3 3 PASS
review 7 no
base_change docs/other.md "other work"
tick
expect_code 0
expect_has "PICK 7 sync est=0.00"
expect_has "OUTCOME deliver deliver"
expect_eq "$(labels_of 7)" "regent,regent-review"
comments_of 7 | tail -n 1 | grep -q '^Regent autopilot: released on hostA, branch `regent/7-add-ping` — up to date with `master`' \
  && ok || bad "comment: $(comments_of 7 | tail -n 1)"
git -C "$S/origin.git" log --format=%s "regent/$W" | grep -qx "chore: merge master into regent/$W" && ok || bad "the merge not pushed"
expect_eq "$(calls)" 0
grep -q 'CALL PUT .*/merge_requests/1$' "$LOG" && ok || bad "the MR not updated"
[ -e "$WTROOT/$W" ] && bad "worktree not removed" || ok

name="review sync redelivery (E16): the new worktree starts with the stored log, the MR keeps the block, the log grows, the old checksum verifies"
fresh
branch 7 3 3 PASS
review 7 no
fn 'f=$(audit_stored 7); mkdir -p "$(dirname "$f")"
printf "%s\n" "{\"ts\":\"2026-11-15T01:00:00Z\",\"step\":\"apply\",\"session_id\":\"a1\",\"agent\":\"main\",\"tool\":\"Bash\",\"input\":\"make test\",\"ok\":true}" > "$f"
audit_record 7 regent/7-add-ping ready >/dev/null; echo "$AUDIT_SHA $f"'
set -- $out; SHA1=${1:-}; STORED=${2:-}
[ ${#SHA1} -eq 64 ] && ok || bad "no checksum of the first delivery: $out"
base_change src/a.ts "$(printf 'export const a = 1;\n\nexport const z = 9;')"
tick
expect_has "PICK 7 sync"
expect_eq "$(head -n 1 "$WTROOT/$W/.autopilot/audit.jsonl" 2>/dev/null | jq -r .input 2>/dev/null)" "make test"
tick
expect_has "OUTCOME advanced verify"
tick
expect_has "OUTCOME deliver deliver"
comments_of 7 | tail -n 1 | grep -q '^Regent autopilot: released on hostA' && ok || bad "comment: $(comments_of 7 | tail -n 1)"
body=$(jq -r '.mrs[0].body' "$STATE")
printf '%s\n' "$body" | grep -qx '<summary>What autopilot ran</summary>' && ok || bad "the MR body lost the block: $body"
printf '%s\n' "$body" | grep -qF -- '- **Sessions:** 2 (apply 1, verify 1) · **tool calls:** 2' && ok || bad "the block does not cover both logs: $body"
printf '%s\n' "$body" | grep -q '^Log: sha256 `[0-9a-f]\{64\}` over [0-9]* bytes (2 lines)' && ok || bad "no Log line: $body"
expect_eq "$(wc -l < "$STORED" | tr -d ' ')" 2
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" "$AP" audit verify 7 "$SHA1" 2>&1); code=$?
expect_code 0
expect_has "OK sha256 $SHA1 = the first"
expect_has "INFO the log has grown by 1 lines since (later steps)"
expect_eq "$(wc -l < "${STORED%.jsonl}.sums" | tr -d ' ')" 2

name="review, not mergeable, conflict (park): claimed, needs-human with the files"
fresh
branch 7 3 3 PASS "export const a = 2;"
review 7 no
base_change src/a.ts "$(printf 'export const a = 3;\n\nexport const z = 0;')"
tick
expect_code 3
expect_has "PICK 7 sync"
expect_has "OUTCOME needs-human sync"
expect_eq "$(labels_of 7)" "regent,regent-needs-human,regent-why:question"
name="… parked: skipped while regent-needs-human"
tick
expect_has "SKIP 7 regent-needs-human"

name="shadow mode: a review issue that is not mergeable is picked as sync once — no git write, no tracker write"
fresh "mode = shadow"
branch 7 3 3 PASS
review 7 no
base_change docs/other.md "other work"
before=$(git -C "$S/origin.git" rev-parse "regent/$W")
tick
expect_code 0
expect_has "PICK 7 sync"
expect_has "SHADOW 7 sync"
expect_eq "$(git -C "$S/origin.git" rev-parse "regent/$W")" "$before"
grep -q 'CALL \(PUT\|POST\)' "$LOG" && bad "a tracker write in shadow mode" || ok
tick
expect_has "SKIP 7 regent-review (shadow: a sync round assumed done)"

# ================================================================== an archived branch (archive = in-mr)
# archive_branch <key>: the pushed branch regent/<key>-add-ping with its archive commit (the one commit and trailer
# autopilot's in-MR archive leaves)
archive_branch() {
  local c="$1-add-ping"
  git -C "$P" worktree add -q "$S/tmpwt" "regent/$c" 2>/dev/null
  ( cd "$S/tmpwt" && . "$T/lib.sh" && archive_change "$c"
    git commit -q -m "chore: archive $c" -m "Regent-Archive: $c" -- ai/specs/demo.md "ai/changes/$c" "ai/changes/archive/2026-11-16-$c"
    git push -q origin "HEAD:refs/heads/regent/$c" 2>/dev/null )
  git -C "$P" worktree remove --force "$S/tmpwt"
}
origin_has() { git -C "$S/origin.git" cat-file -e "regent/$W:$1" 2>/dev/null; }

name="archived branch in review, MR not mergeable (the base's spec took REQ-001): tick 1 un-archives, merges, renumbers — advanced sync"
fresh "archive = in-mr"
branch 7 3 3 PASS
archive_branch 7
review 7 no
base_change ai/specs/demo.md "$(printf '# Spec: demo\n\n### REQ-001: Other\n\n**Acceptance Criteria:**\n- [ ] AC-1: other answers\n')"
tick
expect_code 0
expect_has "PICK 7 sync est=0.00"
expect_has "INFO $W un-archived before merging origin/master"
expect_has "OUTCOME advanced sync"
expect_eq "$(calls)" 0
wlog | grep -qx "chore: unarchive $W" && ok || bad "no unarchive commit: $(wlog -n 6)"
wlog | grep -qx "chore: merge master into regent/$W" && ok || bad "no merge commit: $(wlog -n 6)"
wlog | grep -qx "chore: renumber REQ-001 -> REQ-002 in $W after merging the base" && ok || bad "no renumber commit: $(wlog -n 6)"
[ -f "$WTROOT/$W/ai/changes/$W/proposal.md" ] && ok || bad "the change is not back under ai/changes/"
[ -e "$WTROOT/$W/ai/changes/archive/2026-11-16-$W" ] && bad "the archived directory is still there" || ok
comments_of 7 | tail -n 1 | grep -q '^sync done · ' && ok || bad "comment: $(comments_of 7 | tail -n 1)"
expect_eq "$(labels_of 7)" "regent,regent-working"
name="… tick 2 archives again and delivers as a release; the pushed branch holds exactly one archive state"
tick
expect_code 0
expect_has "PICK 7 archive est=1.50"
expect_has "OUTCOME deliver archive"
expect_eq "$(labels_of 7)" "regent,regent-review"
comments_of 7 | tail -n 1 | grep -q '^Regent autopilot: released on hostA, branch `regent/7-add-ping` — up to date with `master` · .* · archived in the MR\. ≈' && ok || bad "comment: $(comments_of 7 | tail -n 1)"
origin_has "ai/changes/$W/proposal.md" && bad "ai/changes/$W is on the pushed branch" || ok
expect_eq "$(git -C "$S/origin.git" ls-tree --name-only "regent/$W" ai/changes/archive/ | grep -c -- "-$W\$")" 1
expect_eq "$(git -C "$S/origin.git" log --format=%s "regent/$W" | grep -c "^chore: archive $W\$")" 2
git -C "$S/origin.git" show "regent/$W:ai/specs/demo.md" | grep -c '^### REQ-' | grep -qx 2 && ok || bad "the main spec does not hold both REQs: $(git -C "$S/origin.git" show "regent/$W:ai/specs/demo.md")"
[ -e "$WTROOT/$W" ] && bad "worktree not removed" || ok

name="archived branch, the base already merged in: delivered as it is — no un-archive, no new archive session"
fresh "archive = in-mr"
branch 7 3 3 PASS
archive_branch 7
inflight 7 regent,regent-working
tick
expect_code 0
expect_has "OUTCOME deliver deliver"
expect_eq "$(calls)" 0
wlog | grep -q '^chore: unarchive' && bad "an unarchive commit" || ok
origin_has "ai/changes/archive/2026-11-16-$W/proposal.md" && ok || bad "the pushed branch lost its archive"
comments_of 7 | tail -n 1 | grep -q 'delivered on hostA, branch `regent/7-add-ping` — .* · archived in the MR\. ≈' && ok || bad "comment: $(comments_of 7 | tail -n 1)"
jq -r '.mrs[-1].body' "$STATE" | grep -qx '## Archive' && ok || bad "no ## Archive block in the MR: $(jq -r '.mrs[-1].body' "$STATE")"

# git dies of SIGPIPE now and then when it pushes an unchanged branch with push options (GitLab): here always
REALGIT=$(command -v git)
printf '#!/bin/sh\ncase " $* " in *" push "*" -o "*) kill -PIPE $$ ;; esac\nexec %s "$@"\n' "$REALGIT" > "$T/git-sigpipe"; chmod +x "$T/git-sigpipe"
name="the push dies of SIGPIPE, the remote has the commit already: delivered"
fresh "archive = in-mr"
branch 7 3 3 PASS
archive_branch 7
inflight 7 regent,regent-working
cp "$T/git-sigpipe" "$T/bin/git"; tick; rm -f "$T/bin/git"
expect_code 0
expect_has "INFO regent/$W is already on the remote"
comments_of 7 | tail -n 1 | grep -q 'delivered on hostA' && ok || bad "comment: $(comments_of 7 | tail -n 1)"

name="the push fails and the remote has an older commit: an error, nothing delivered"
fresh "archive = in-mr"
branch 7 3 3 PASS
archive_branch 7
inflight 7 regent,regent-working
git -C "$S/origin.git" update-ref "refs/heads/regent/$W" "regent/$W~1"
cp "$T/git-sigpipe" "$T/bin/git"; tick; rm -f "$T/bin/git"
expect_code 3
expect_has "ERROR git push origin regent/$W failed"
comments_of 7 | grep -q 'delivered on hostA' && bad "delivered without the push" || ok

name="archived branch, the base moved, a code conflict, conflicts = park: needs-human, the branch is pushed un-archived"
fresh "archive = in-mr"
branch 7 3 3 PASS "export const a = 2;"
archive_branch 7
inflight 7 regent,regent-working
base_change src/a.ts "$(printf 'export const a = 3;\n\nexport const z = 0;')"
tick
expect_code 3
expect_has "OUTCOME needs-human sync"
expect_eq "$(labels_of 7)" "regent,regent-needs-human,regent-why:question"
comments_of 7 | grep -q '^- `src/a.ts`$' && ok || bad "the conflict file not listed: $(comments_of 7 | tail -n 1)"
git -C "$WTROOT/$W" rev-parse -q --verify MERGE_HEAD >/dev/null && bad "merge still in progress" || ok
origin_has "ai/changes/$W/proposal.md" && ok || bad "the pushed branch is not un-archived"
origin_has "ai/changes/archive/2026-11-16-$W/proposal.md" && bad "the pushed branch still holds the archive" || ok
git -C "$S/origin.git" log --format=%s "regent/$W" | grep -qx "chore: unarchive $W" && ok || bad "no unarchive commit on origin"

name="archived branch, the revert conflicts (a person edited the spec after the archive): sync blocked, needs-human naming the way out"
fresh "archive = in-mr"
branch 7 3 3 PASS
archive_branch 7
git -C "$P" worktree add -q "$S/person" "origin/regent/$W" 2>/dev/null
( cd "$S/person" && printf '\n### REQ-009: By hand\n' >> ai/specs/demo.md && git commit -qam "docs: a person edits the spec" && git push -q origin "HEAD:refs/heads/regent/$W" 2>/dev/null )
git -C "$P" worktree remove --force "$S/person"
inflight 7 regent,regent-working
base_change docs/other.md "other work"
tick
expect_code 3
expect_has "OUTCOME needs-human sync"
comments_of 7 | grep -q 'failed in ai/specs/demo.md .*may have touched the same lines.* git said: .' && ok || bad "comment: $(comments_of 7 | tail -n 1)"
comments_of 7 | grep -q 'revert it yourself' && ok || bad "no way out in the comment"
git -C "$WTROOT/$W" rev-parse -q --verify REVERT_HEAD >/dev/null && bad "a revert is still in progress" || ok
expect_eq "$(git -C "$WTROOT/$W" status --porcelain)" ""

# to_jira: the fixture project's tracker lines → a Jira Cloud project (no MRs)
to_jira() {
  sed -e 's/^tracker = .*/tracker = jira/' -e 's/^tracker.host = .*/tracker.host = acme.atlassian.net/' \
    -e 's/^tracker.project = .*/tracker.project = PROJ/' "$P/ai/autopilot.conf" > "$P/ai/autopilot.conf.tmp" \
    && mv "$P/ai/autopilot.conf.tmp" "$P/ai/autopilot.conf"
}
name="Jira (E17): no sync candidate — no MRs on Jira, as on Trello (no git or tracker call)"
fresh
to_jira
: > "$LOG"
fn 'RW_BRANCH=""; _sync_due PROJ-7 "regent,regent-review" "Add ping"; echo "rc=$? skip=$SYNC_SKIP fetched=${SYNC_FETCHED:-no}"'
expect_eq "$out" "rc=1 skip= fetched=no"
[ -s "$LOG" ] && bad "a tracker call" || ok

echo "autopilot-sync.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
