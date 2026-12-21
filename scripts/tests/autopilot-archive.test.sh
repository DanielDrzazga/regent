#!/usr/bin/env bash
# Tests for autopilot's archive after merge (docs/autopilot.md#archive): a candidate found (a merged MR of
# the branch prefix whose change is still under ai/changes/ on the base) and not found (archived already, MR not
# merged, a foreign branch prefix, archive = off), the hourly check, the ranking, the archive step end to end with a
# fake claude (worktree from the base, the session, the judge, the MR `docs: archive <change>`), a STOP of the skill →
# needs-human and parked, a merge that fails the postmerge check, shadow mode.
# A stateful fake `curl` first on PATH serves a GitLab tracker with merge requests from a JSON state file; a local
# bare repo is origin. No network, no real claude, no real tracker.
# Usage: bash scripts/tests/autopilot-archive.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-archive-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-archive.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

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
# lib.sh: mkchange <change> <Status> <done> <total>, verification <change> <PASS|FAIL> (both commit); in the SDD
# directory REGENT_SDD_DIR names, else ai
cat > "$T/lib.sh" <<'EOF'
mkchange() {
  local c=$1 st=$2 d=$3 n=$4 i box dir
  dir="${REGENT_SDD_DIR:-ai}/changes/$c"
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
  printf '# Verification: %s\n\nVerdict: %s\nDate: 2026-11-16\nCommit HEAD: %s\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 6 | Security Review | ✅ |\n' "$1" "$2" "$(git rev-parse HEAD)" > "${REGENT_SDD_DIR:-ai}/changes/$1/verification.md"
  git add -f "${REGENT_SDD_DIR:-ai}/changes/$1/verification.md" >/dev/null
  git commit -q -m "docs: verify $1" >/dev/null
}
EOF


# The fake claude: `/regent:archive <change>` merges the delta into ai/specs/demo.md with a History row, moves the
# change to ai/changes/archive/2026-11-16-<change> and commits — in the SDD directory the runner exports
# (REGENT_SDD_DIR). $FAKE_SCENARIO (a file), when set and present, replaces that behavior.
cat > "$T/bin/claude" <<'EOF'
#!/bin/bash
echo "ARGS $*" >> "$FAKE_T/claude.calls"
echo "ENV step=${REGENT_AUTOPILOT_STEP:-unset} change=${REGENT_AUTOPILOT_CHANGE:-unset}" >> "$FAKE_T/claude.calls"
P2=$2
C=$(printf '%s' "$P2" | awk '{ print $2 }')
result() {
  jq -cn --arg s "$1" --argjson c "$2" --arg t "$3" '{type: "result", subtype: $s, is_error: ($s != "success"),
    total_cost_usd: $c, session_id: "sess", result: $t, errors: [], permission_denials: []}'
}
echo '{"type":"system","subtype":"init"}'
D=${REGENT_SDD_DIR:-ai}
mainspec() {
  mkdir -p "$D/specs"
  printf '# Spec: demo\n\n### REQ-001: Demo\n\n**Acceptance Criteria:**\n- [ ] AC-1: ping answers pong\n\n## History\n\n| Date | Change | Type | Description |\n|------|--------|------|-------------|\n| 2026-11-16 | %s | feature | A ping endpoint. |\n' "$C" > "$D/specs/demo.md"
}
move() {
  mkdir -p "$D/changes/archive"
  git mv "$D/changes/$C" "$D/changes/archive/2026-11-16-$C"
  git add -f "$D/specs/demo.md" 2>/dev/null
  git commit -q -m "chore: archive $C" >/dev/null
}
if [ -n "${FAKE_SCENARIO:-}" ] && [ -f "$FAKE_SCENARIO" ]; then . "$FAKE_SCENARIO"; exit 0; fi
case "$P2" in
  "/regent:archive "*)
    mainspec; move
    result success 1.2 "## Archive: $C

### Merged specs:
- ai/specs/demo.md — 1 ADDED

### Retrospective:
**NO FINDINGS**

AUTOPILOT: DONE" ;;
  *) result success 0.001 "ok" ;;
esac
EOF
chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
# fresh [config lines…]: a new origin, project (GitLab tracker, archive = mr unless a line says otherwise), autopilot
# home, tracker state. FRESH_SD=<dir>: the project's SDD directory, set by a committed .claude/regent.conf
fresh() {
  local sd=${FRESH_SD:-ai}
  PSD=$sd
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; LOG="$S/curl.log"; STATE="$S/state.json"; SC=""
  : > "$LOG"; rm -f "$T/claude.calls"
  printf '{"clock":0,"issues":[],"comments":[],"mrs":[]}\n' > "$STATE"
  git init -q --bare "$S/origin.git"
  git -C "$S/origin.git" config receive.advertisePushOptions true
  P="$S/proj"
  git clone -q "$S/origin.git" "$P" 2>/dev/null
  mkdir -p "$P/$sd/docs" "$P/src"; echo "# Architecture" > "$P/$sd/docs/architecture.md"; echo demo > "$P/README.md"
  printf 'export const a = 1;\n' > "$P/src/a.ts"
  [ "$sd" = ai ] || { mkdir -p "$P/.claude"; printf 'dir=%s\n' "$sd" > "$P/.claude/regent.conf"; git -C "$P" add -f .claude/regent.conf; }
  git -C "$P" add -f README.md "$sd/docs/architecture.md" src/a.ts; git -C "$P" commit -q -m init; git -C "$P" push -q origin master 2>/dev/null
  set -- "tracker = gitlab" "tracker.host = git.example.com" "tracker.project = acme/app" "$@"
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "autonomy = mr" "archive = mr" "schedule.window = 00:00-00:00" "allowed_authors = alice,bob" \
      "budget.five_hour_usd = 100" "budget.per_task_usd = 50" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$P/$sd/autopilot.conf"
  PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
  mkdir -p "$H"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
}
SN=0
jqs() { jq "$@" "$STATE" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; }
# merged <key> [mr state]: the change <key>-add-ping (Approved, 2/2 tasks, PASS) on branch regent/<key>-add-ping,
# merged into master and pushed; its MR (state merged unless given) and the closed issue <key>
merged() {
  local c="$1-add-ping"
  git -C "$P" worktree add -q -b "regent/$c" "$S/tmpwt" master 2>/dev/null
  ( cd "$S/tmpwt" && REGENT_SDD_DIR=$PSD && . "$T/lib.sh" && mkchange "$c" Approved 2 2 && verification "$c" PASS )
  git -C "$S/tmpwt" push -q origin "regent/$c" 2>/dev/null
  git -C "$P" worktree remove --force "$S/tmpwt"
  if [ "${2:-merged}" = merged ]; then
    git -C "$P" merge -q --no-ff -m "Merge regent/$c" "regent/$c" 2>/dev/null; git -C "$P" push -q origin master 2>/dev/null
  fi
  jqs --arg s "regent/$c" --arg st "${2:-merged}" '.mrs += [{num: (.mrs | length + 1), source: $s, target: "master", title: "Add ping",
        body: "", draft: false, state: $st, ci: "success", merged_at: (if $st == "merged" then "2026-11-15T10:00:00Z" else null end)}]'
  jqs --arg k "$1" '.issues += [{key: $k, author: "alice", labels: ["regent", "regent-review"], created: "2026-11-10T10:00:00Z",
        title: "Add ping", body: "Please add ping", state: "closed"}]'
}
labels_of() { jq -r --arg k "$1" '.issues[] | select(.key == $k) | .labels | sort | join(",")' "$STATE"; }
comments_of() { jq -r --arg k "$1" '.comments[] | select(.key == $k) | .body' "$STATE"; }
scenario() { SC="$S/sc-$1.sh"; printf '%s\n' "$2" > "$SC"; }
merged_calls() { grep -c 'CALL GET .*/merge_requests?state=merged' "$LOG" | tr -d ' '; }

tick() {
  out=$(cd "$P" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="${TNOW:-$NOW}" REGENT_AUTOPILOT_HOST=hostA \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET \
    FAKE_STATE="$STATE" FAKE_LOG="$LOG" FAKE_SCENARIO="$SC" FAKE_T="$T" "$@" "$BASH" "$AP" tick 2>&1)
  code=$?
}

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
calls() { if [ -f "$T/claude.calls" ]; then grep -c '^ARGS' "$T/claude.calls" | tr -d ' '; else echo 0; fi; }
W="7-add-ping"
AW="_archive-7-add-ping"

# ================================================================== archive = off
name="archive = off: no mr-merged call, nothing picked"
fresh "archive = off"
merged 7
tick
expect_code 10
expect_eq "$(merged_calls)" 0

# ================================================================== found, end to end
name="found: the merged change is picked after the work in flight, before a new issue"
fresh
merged 7
jqs '.issues += [{key: "3", author: "alice", labels: ["regent"], created: "2026-11-01T10:00:00Z", title: "New one", body: "x", state: "open"}]'
tick
expect_code 0
expect_has "INFO archive: 1 merged change(s) to archive"
expect_has "PICK $W archive est=1.50"
expect_not "PICK 3"
expect_eq "$(labels_of 7)" "regent"
name="the session: /regent:archive <change> in a worktree from the base, branch regent/<change>-archive, profile archive"
grep -qx -- "ARGS -p /regent:archive $W .*" "$T/claude.calls" && ok || bad "prompt: $(head -n 1 "$T/claude.calls")"
grep -q "ENV step=archive change=$W" "$T/claude.calls" && ok || bad "the archive write profile not exported"
expect_has "OUTCOME advanced archive"
name="the delivery: the branch pushed, the MR docs: archive <change> with the History row and the retrospective"
expect_eq "$(git -C "$S/origin.git" log -1 --format=%s "regent/$W-archive")" "chore: archive $W"
expect_eq "$(jq -r '.mrs[-1].title' "$STATE")" "docs: archive $W"
expect_eq "$(jq -r '.mrs[-1].source' "$STATE")" "regent/$W-archive"
jq -r '.mrs[-1].body' "$STATE" | grep -qF "| 2026-11-16 | $W | feature | A ping endpoint. |" && ok || bad "History row: $(jq -r '.mrs[-1].body' "$STATE")"
jq -r '.mrs[-1].body' "$STATE" | grep -qx 'NO FINDINGS' && ok || bad "retrospective: $(jq -r '.mrs[-1].body' "$STATE")"
[ -e "$PD/wt/$AW" ] && bad "the archive worktree not removed" || ok
grep -q "MR $W ready" "$H/ticks.log" && ok || bad "no MR line in ticks.log"
comments_of 7 | grep -q . && bad "a comment on the issue" || ok
name="the delivery: the open archive MR is a review row in human.tsv (informational), no tracker call for it"
TAB=$(printf '\t')
awk -F '\t' -v c="$W" '$1 == "archive-review" && $2 == c && $3 == "archive" && $7 ~ /^https:\/\// && $6 == "review and merge the archive MR" { f = 1 } END { exit !f }' "$PD/human.tsv" && ok || bad "no archive-review row: $(cat "$PD/human.tsv" 2>&1)"
name="the next tick: no candidate (the archive branch is on origin); the merged MRs are not asked again within the hour"
tick
expect_has "PICK 3 propose"
expect_eq "$(merged_calls)" 1
expect_has "merged MRs checked 0 min ago (once per hour)"
name="an hour later: asked again; the pushed archive branch keeps it out"
jqs '(.issues[] | select(.key == "3") | .state) = "closed"'
TNOW=$((NOW + 3601)) tick
expect_eq "$(merged_calls)" 2
expect_has "INFO archive: 0 merged change(s) to archive"
expect_not "PICK $W"
name="the archive MR still open (the change is on the base, the branch on origin): the row stays"
awk -F '\t' -v c="$W" '$1 == "archive-review" && $2 == c { f = 1 } END { exit !f }' "$PD/human.tsv" && ok || bad "the row is gone: $(cat "$PD/human.tsv" 2>&1)"
name="the archive MR merged (the change is gone from the base): the next tick drops the row"
( cd "$P" && mkdir -p ai/changes/archive && git mv "ai/changes/$W" "ai/changes/archive/2026-11-16-$W" && git commit -q -m "docs: archive $W" && git push -q origin master 2>/dev/null )
TNOW=$((NOW + 7300)) tick
awk -F '\t' -v c="$W" '$1 == "archive-review" && $2 == c { f = 1 } END { exit !f }' "$PD/human.tsv" && bad "the row stays after the merge: $(cat "$PD/human.tsv")" || ok

# ================================================================== not found
name="not found: archived already on the base, an MR not merged, a foreign branch prefix"
fresh
merged 7
( cd "$P" && mkdir -p ai/changes/archive && git mv "ai/changes/$W" "ai/changes/archive/2026-11-15-$W" && git commit -q -m "chore: archive $W" && git push -q origin master 2>/dev/null )
merged 8 open
jqs '.mrs += [{num: 9, source: "feature/9-add-ping", target: "master", title: "x", body: "", draft: false, state: "merged", merged_at: "2026-11-15T11:00:00Z"}]'
tick
expect_code 10
expect_has "INFO archive: 0 merged change(s) to archive"
expect_eq "$(calls)" 0

# ================================================================== a configured SDD directory
name="SDD directory sdd (.claude/regent.conf): found under sdd/changes/ on the base, archived into sdd/, the MR's text names sdd/"
FRESH_SD=sdd fresh
merged 7
tick
expect_code 0
expect_has "PICK $W archive est=1.50"
expect_has "OUTCOME advanced archive"
git -C "$S/origin.git" cat-file -e "regent/$W-archive:sdd/changes/archive/2026-11-16-$W/proposal.md" && ok || bad "not archived under sdd/"
git -C "$S/origin.git" cat-file -e "regent/$W-archive:sdd/specs/demo.md" && ok || bad "no merged spec under sdd/specs/"
jq -r '.mrs[-1].body' "$STATE" | grep -qF "| 2026-11-16 | $W | feature | A ping endpoint. |" && ok || bad "History row from sdd/specs: $(jq -r '.mrs[-1].body' "$STATE")"
jq -r '.mrs[-1].body' "$STATE" | grep -qF 'merged into `sdd/specs/`, the change moved to `sdd/changes/archive/`' && ok || bad "MR text: $(jq -r '.mrs[-1].body' "$STATE")"
name="… archived already under sdd/changes/archive/ on the base: not found"
FRESH_SD=sdd fresh
merged 7
( cd "$P" && mkdir -p sdd/changes/archive && git mv "sdd/changes/$W" "sdd/changes/archive/2026-11-15-$W" && git commit -q -m "chore: archive $W" && git push -q origin master 2>/dev/null )
tick
expect_code 10
expect_has "INFO archive: 0 merged change(s) to archive"

# ================================================================== archive = in-mr: the safety net
name="in-mr: a merged branch whose change is still on the base (merged without its archive) is picked — the same archive MR as archive = mr"
fresh "archive = in-mr"
merged 7
tick
expect_code 0
expect_has "INFO archive: 1 merged change(s) to archive"
expect_has "PICK $W archive est=1.50"
expect_has "OUTCOME advanced archive"
expect_eq "$(jq -r '.mrs[-1].title' "$STATE")" "docs: archive $W"
expect_eq "$(jq -r '.mrs[-1].source' "$STATE")" "regent/$W-archive"
name="in-mr: a merged branch whose change is archived on the base (it carried its archive) is not picked, the merged MRs were asked"
fresh "archive = in-mr"
merged 7
( cd "$P" && mkdir -p ai/changes/archive && git mv "ai/changes/$W" "ai/changes/archive/2026-11-15-$W" && git commit -q -m "chore: archive $W" && git push -q origin master 2>/dev/null )
tick
expect_code 10
expect_has "INFO archive: 0 merged change(s) to archive"
expect_eq "$(merged_calls)" 1
expect_eq "$(calls)" 0
name="in-mr: the safety net's pick is the archive worktree's, not an issue's step (an issue in flight keeps its own)"
fresh "archive = in-mr"
merged 7
jqs '.issues += [{key: "3", author: "alice", labels: ["regent"], created: "2026-11-01T10:00:00Z", title: "New one", body: "x", state: "open"}]'
tick
expect_has "PICK $W archive est=1.50"
expect_not "PICK 3"
[ -e "$PD/wt/$AW" ] && bad "the archive worktree not removed" || ok

# ================================================================== a STOP of the skill
name="a STOP of the skill: needs-human, parked, a comment and regent-needs-human on the issue its key names"
fresh
merged 7
scenario stop 'result success 0.3 "⛔ /regent:archive: Verdict PASS but row \"Tests\" has a blocking marker.

## NEEDS HUMAN
1. Re-run /regent:verify on the merged code? — recommended: yes

AUTOPILOT: NEEDS HUMAN"'
tick
expect_code 3
expect_has "OUTCOME needs-human archive"
grep -q "^$W$(printf '\t')" "$PD/archive.parked" && ok || bad "not in archive.parked"
comments_of 7 | grep -q '^Regent autopilot: needs a person (`archive` of 7-add-ping' && ok || bad "comment: $(comments_of 7)"
comments_of 7 | grep -qF 'Re-run /regent:verify on the merged code?' && ok || bad "the NEEDS HUMAN section not in the comment"
expect_eq "$(labels_of 7)" "regent,regent-needs-human,regent-why:question"
name="… parked: skipped by the next ticks, no session"
SC=""; rm -f "$T/claude.calls"
tick
expect_has "SKIP $W archive (parked"
expect_eq "$(calls)" 0

# ================================================================== the judge
name="a session that moves the change without merging its specs: postmerge fails — an attempt, the archive in flight"
fresh
merged 7
scenario nomerge 'move; result success 0.4 "Done.
AUTOPILOT: DONE"'
tick
expect_code 3
expect_has "OUTCOME retry archive"
grep -q 'postmerge' "$PD/wt/$AW/.autopilot/"archive-*.report.md && ok || bad "WHY: $(cat "$PD/wt/$AW/.autopilot/"archive-*.report.md)"
name="… the next tick continues the archive in flight (its worktree) without asking the tracker: incomplete → needs-human"
SC=""; rm -f "$T/claude.calls"
tick
expect_code 3
expect_has "PICK $W archive"
expect_eq "$(merged_calls)" 1
expect_has "OUTCOME needs-human archive"
expect_eq "$(calls)" 0
comments_of 7 | grep -q 'is incomplete — sdd-check.sh postmerge' && ok || bad "comment: $(comments_of 7)"

name="a session that archives but ends FAILED: an attempt; the next tick opens the MR without a session"
fresh
merged 7
scenario failed 'mainspec; move; result success 0.4 "Something odd.
AUTOPILOT: FAILED"'
tick
expect_has "OUTCOME retry archive"
SC=""; rm -f "$T/claude.calls"
tick
expect_code 0
grep -q 'an earlier session' "$PD"/done/"$AW"-*/archive-*.report.md && ok || bad "report: no earlier session"
expect_has "OUTCOME advanced archive"
expect_eq "$(calls)" 0
expect_eq "$(jq -r '.mrs[-1].title' "$STATE")" "docs: archive $W"

name="a session that leaves the change in place: an attempt (not moved)"
fresh
merged 7
scenario stay 'result success 0.4 "Done.
AUTOPILOT: DONE"'
tick
expect_has "OUTCOME retry archive"
grep -q 'is still there' "$PD/wt/$AW/.autopilot/"archive-*.report.md && ok || bad "WHY"

# ================================================================== shadow mode
name="shadow mode: the archive is picked once and assumed done — no worktree, no push, no tracker write"
fresh "mode = shadow"
merged 7
tick
expect_code 0
expect_has "PICK $W archive"
expect_has "SHADOW $W archive"
[ -e "$PD/wt/$AW" ] && bad "a worktree in shadow mode" || ok
git -C "$S/origin.git" show-ref -q --verify "refs/heads/regent/$W-archive" && bad "pushed in shadow mode" || ok
grep -q 'CALL \(PUT\|POST\)' "$LOG" && bad "a tracker write in shadow mode" || ok
tick
expect_has "SKIP $W archive (shadow: assumed done)"

name="routing (E15): the archive session ignores model.S and model.verify — only model / effort"
fresh "model.S = haiku" "model.verify = sonnet" "model = opus" "effort.S = low"
merged 7
tick
expect_code 0
expect_has "PICK $W archive est=1.50"
expect_has "model=opus"
expect_not "effort="
grep "^ARGS -p /regent:archive $W " "$T/claude.calls" | grep -qF -- '--model opus' && ok || bad "the archive session not on model: $(cat "$T/claude.calls")"
grep "^ARGS -p /regent:archive $W " "$T/claude.calls" | grep -qE -- '--model (haiku|sonnet)|--effort' && bad "a size or step key reached the archive" || ok
expect_has "model opus by model, effort default by -"

# to_jira: the fixture project's tracker lines → a Jira Cloud project (no MRs)
to_jira() {
  sed -e 's/^tracker = .*/tracker = jira/' -e 's/^tracker.host = .*/tracker.host = acme.atlassian.net/' \
    -e 's/^tracker.project = .*/tracker.project = PROJ/' "$P/ai/autopilot.conf" > "$P/ai/autopilot.conf.tmp" \
    && mv "$P/ai/autopilot.conf.tmp" "$P/ai/autopilot.conf"
}
name="Jira (E17): no archive candidate with archive = mr — no MRs on Jira, as on Trello (no mr-merged call)"
fresh
merged 7
to_jira
: > "$LOG"
out=$(cd "$P" && REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_NOW="$NOW" "$BASH" -c '. "$1"; config_load >/dev/null || exit 9
  _archive_pick; echo "rc=$? archive=$CFG_ARCHIVE"' _ "$AP" 2>&1)
expect_eq "$out" "rc=1 archive=mr"
[ "$(merged_calls)" = 0 ] && ok || bad "an mr-merged call on Jira"

echo "autopilot-archive.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
