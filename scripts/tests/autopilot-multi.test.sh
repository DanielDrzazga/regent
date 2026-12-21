#!/usr/bin/env bash
# Tests for one runner over several projects (scripts/autopilot/projects.sh): the projects file, `tick --all` (the
# order of the candidates, one step per tick, the gates per project, the shared budgets, the global lock, a shadow
# project), `select --print` (one TSV line, no side effect), `status --all` and `report --all`. Three fixture projects,
# each with its own local bare origin and its own GitHub repository in a stateful fake `curl` first on PATH; a fake
# `claude` writes the artifacts a session would. HOME, the autopilot home and the projects file are temp paths
# (REGENT_AUTOPILOT_PROJECTS) — no network, no real claude, no real tracker, nothing under ~/.config.
# Usage: bash scripts/tests/autopilot-multi.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-multi-test.XXXXXX")
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

command -v jq >/dev/null 2>&1 || { echo "autopilot-multi.test.sh: SKIP (no jq — autopilot requires it)"; exit 0; }

export TZ=UTC
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
mkdir -p "$T/home" "$T/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config"
TAB=$(printf '\t')

# ------------------------------------------------------------------ fake tracker (curl)
# One state file per repository: $FAKE_DIR/<repo>.json for https://api.github.com/repos/acme/<repo>/… — {clock,
# issues: [{key, title, body, author, labels, created, state}], comments: [{key, author, created, body}], mrs: [{num,
# source, target, title, body, draft, state}]}. Every call: `CALL <method> <url>`, then `AUTH <repo> <bearer token>`, in
# $FAKE_DIR/curl.log.
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
method=GET out=/dev/stdout w="" data=""
while [ $# -gt 0 ]; do
  case "$1" in -X) method=$2; shift ;; -o) out=$2; shift ;; -w) w=$2; shift ;; --data-binary) data=${2#@}; shift ;; esac
  shift
done
url=""
auth=""
while IFS= read -r line; do
  case "$line" in url*) url=${line#*= \"}; url=${url%\"} ;; *Authorization:*) auth=${line#*Bearer }; auth=${auth%\"} ;; esac
done
echo "CALL $method $url" >> "$FAKE_DIR/curl.log"
[ -n "$data" ] || data=/dev/null
repo=$(printf '%s' "$url" | sed -n 's#^https://api\.github\.com/repos/acme/\([a-z0-9]*\).*#\1#p')
S="$FAKE_DIR/$repo.json"
echo "AUTH ${repo:--} ${auth:--}" >> "$FAKE_DIR/curl.log"
path=${url%%\?*}; query=""; case "$url" in *\?*) query=${url#*\?} ;; esac
path=${path#https://api.github.com/repos/acme/$repo}
qp() { printf '&%s&' "$query" | sed -n "s/.*&$1=\([^&]*\)&.*/\1/p"; }
page=$(qp page); [ -n "$page" ] || page=1
upd() { jq "$@" "$S" > "$S.tmp" && mv "$S.tmp" "$S"; }
status=200; body=""
if [ -z "$repo" ] || [ ! -f "$S" ]; then status=404; body='{"message":"Not Found"}'
elif [ "$page" -gt 1 ] && [ "$method" = GET ]; then body='[]'
elif [ "$method" = GET ] && [ "$path" = /issues ]; then
  body=$(jq '[.issues[] | select(.state == "open") | {number: (.key | tonumber), state, title, body, user: {login: .author},
              created_at: .created, labels: [.labels[] | {name: .}]}]' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^/issues/([0-9]+)$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '.issues[] | select(.key == $k) | {number: (.key | tonumber), state, title, body}' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^/issues/([0-9]+)/comments$ ]]; then
  body=$(jq --arg k "${BASH_REMATCH[1]}" '[.comments[] | select(.key == $k) | {user: {login: .author}, created_at: .created, body}]' "$S")
elif [ "$method" = GET ] && [[ $path =~ ^/labels/ ]]; then body='{"name":"x"}'
elif [ "$method" = POST ] && [ "$path" = /labels ]; then status=201; body='{}'
elif [ "$method" = POST ] && [[ $path =~ ^/issues/([0-9]+)/labels$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --slurpfile d "$data" '(.issues[] | select(.key == $k) | .labels) |= (. + $d[0].labels | unique)'
  body='[]'
elif [ "$method" = DELETE ] && [[ $path =~ ^/issues/([0-9]+)/labels/(.+)$ ]]; then
  upd --arg k "${BASH_REMATCH[1]}" --arg l "${BASH_REMATCH[2]//%3A/:}" '(.issues[] | select(.key == $k) | .labels) |= map(select(. != $l))'
  body='[]'
elif [ "$method" = POST ] && [[ $path =~ ^/issues/([0-9]+)/comments$ ]]; then
  upd '.clock += 1'; t=$(jq -r '1794830400 + .clock | todate' "$S")
  upd --arg k "${BASH_REMATCH[1]}" --arg t "$t" --slurpfile d "$data" '.comments += [{key: $k, author: "bot", created: $t, body: $d[0].body}]'
  status=201; body=$(jq -n --arg t "$t" '{created_at: $t}')
elif [ "$method" = GET ] && [ "$path" = /pulls ]; then
  head=$(qp head); head=${head#*%3A}; head=${head#*:}
  body=$(jq --arg h "$head" '[.mrs[] | select(.state == "open") | select($h == "" or .source == $h)
          | {number: .num, head: {ref: .source}, base: {ref: .target}, title, body, draft, node_id: "PR_\(.num)",
             html_url: "https://github.com/acme/x/pull/\(.num)"}]' "$S")
elif [ "$method" = POST ] && [ "$path" = /pulls ]; then
  upd --slurpfile d "$data" '.mrs += [{num: (.mrs | length + 1), source: $d[0].head, target: $d[0].base, title: $d[0].title,
        body: $d[0].body, draft: ($d[0].draft // false), state: "open"}]'
  status=201; body=$(jq '.mrs[-1] | {number: .num, html_url: "https://github.com/acme/x/pull/\(.num)"}' "$S")
else
  status=404; body='{"message":"Not Found"}'; echo "UNMATCHED $method $url" >> "$FAKE_DIR/curl.log"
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
EOF

# The fake claude follows the prompt like a session would: propose writes the change (Approved when
# REGENT_AUTOPILOT_AUTONOMY=mr, else Draft), apply checks off the open tasks (or the one of --tasks), verify writes a
# PASS. $FAKE_SCENARIO (a file), when set and present, replaces that behavior.
cat > "$T/bin/claude" <<EOF
#!/bin/bash
echo "ARGS \$PWD \$*" >> "$T/claude.calls"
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
  *) result success 0.001 "ok" ;;
esac
EOF
chmod +x "$T/bin/claude"

# ------------------------------------------------------------------ fixtures
# fresh: a new scenario — its autopilot home, the curl log, an empty projects file
fresh() {
  S="$T/s$((++SN))"; mkdir -p "$S"
  H="$S/aphome"; FAKE_DIR=$S; PF="$S/projects"
  : > "$S/curl.log"; : > "$PF"; rm -f "$T/claude.calls"
  printf '{"written":%s,"five_hour":{"used_percentage":10,"resets_at":%s}}\n' "$NOW" $((NOW + 3600)) > "$S/limits.json"
  : > "$S/usage.tsv"
  ENVF="$S/autopilot.env"; : > "$ENVF"; chmod 600 "$ENVF"
}
SN=0
# proj <name> [config lines…]: a project <name> with its origin and its repository acme/<name>; the test's lines
# override the defaults. PROJ_SD=<dir>: its SDD directory, set by an untracked .claude/regent.conf (as in LOCAL mode:
# the worktrees do not have the file)
proj() {
  local n=$1 p sd=${PROJ_SD:-ai}; shift
  p="$S/$n"
  git init -q --bare "$S/$n.git"
  git clone -q "$S/$n.git" "$p" 2>/dev/null
  mkdir -p "$p/$sd/docs" "$p/src"; echo "# Architecture" > "$p/$sd/docs/architecture.md"; echo 'export const a = 1;' > "$p/src/a.ts"
  [ "$sd" = ai ] || { mkdir -p "$p/.claude"; printf 'dir=%s\n' "$sd" > "$p/.claude/regent.conf"; echo /.claude/ >> "$p/.git/info/exclude"; }
  git -C "$p" add -f "$sd/docs/architecture.md" src/a.ts; git -C "$p" commit -q -m init; git -C "$p" push -q origin master 2>/dev/null
  { printf '%s\n' "$@"
    printf '%s\n' "enabled = true" "tracker = github" "tracker.project = acme/$n" "schedule.window = 00:00-00:00" \
      "allowed_authors = alice" "triage = off" "budget.five_hour_usd = 100" "budget.per_task_usd = 20" "commands = off" | while IFS= read -r l; do
        case " $* " in *" ${l%% =*} = "*) ;; *) printf '%s\n' "$l" ;; esac
      done; } > "$p/$sd/autopilot.conf"
  printf '{"clock":0,"issues":[],"comments":[],"mrs":[]}\n' > "$S/$n.json"
}
# listed <name> <priority>: a line of the projects file
listed() { printf '%s\t%s\n' "$S/$1" "$2" >> "$PF"; }
# issue <project> <key> <labels> <created> <title>   (author alice)
issue() {
  jq --arg k "$2" --arg l "$3" --arg c "$4" --arg t "$5" \
    '.issues += [{key: $k, author: "alice", labels: ($l | split(",")), created: $c, title: $t, body: "Please \($t)", state: "open"}]' \
    "$S/$1.json" > "$S/$1.json.tmp" && mv "$S/$1.json.tmp" "$S/$1.json"
}
labels_of() { jq -r --arg k "$2" '.issues[] | select(.key == $k) | .labels | sort | join(",")' "$S/$1.json"; }
# inflight <project> <change> <Status> <done> <total>: a worktree of this host with the change committed
inflight() {
  local p="$S/$1" wt
  wt="$H/$1-$(cd "$p" && pwd | cksum | cut -d' ' -f1)/wt/$2"
  git -C "$p" worktree add -q -b "regent/$2" "$wt" master 2>/dev/null
  mkdir -p "$wt/.autopilot"; grep -qxF .autopilot/ "$p/.git/info/exclude" 2>/dev/null || echo .autopilot/ >> "$p/.git/info/exclude"
  (cd "$wt" && . "$T/lib.sh" && mkchange "$2" "$3" "$4" "$5")
}
# ap <dir> <args…> [-- env…]: autopilot.sh in <dir>
ap() {
  local d=$1; shift
  out=$(cd "$d" && env PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$ENVF" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA REGENT_AUTOPILOT_PROJECTS="$PF" \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" REGENT_TRACKER_TOKEN=tok-SECRET FAKE_DIR="$FAKE_DIR" ${AP_ENV:-} \
    "$BASH" "$AP" "$@" 2>&1)
  code=$?
}
# all [args…]: tick --all from a directory that is no project
all() { ap "$T" tick --all "$@"; }
spend() { printf '%s\t%s\tX\tpropose\t%s\ts\n' "$NOW" "$1" "$2" >> "$H/ledger.tsv"; }

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
writes() { grep -cE '^CALL (POST|PUT|PATCH|DELETE) ' "$S/curl.log" | tr -d ' '; }
calls() { if [ -f "$T/claude.calls" ]; then grep -c '^ARGS' "$T/claude.calls" | tr -d ' '; else echo 0; fi; }
# called_in <project>: the sessions ran in that project's worktrees
called_in() { cat "$T/claude.calls" 2>/dev/null | grep '^ARGS' | grep -c "/$1-[0-9]*/wt/" | tr -d ' '; }
mkdir -p "$T/notproj"

# ================================================================== the projects file
name="projects file missing → exit 2"
fresh; rm -f "$PF"
all
expect_code 2
expect_has "ERROR $PF missing"

name="invalid lines: each an ERROR with its number, exit 2, no project ticks"
fresh; proj alpha; proj beta
issue alpha 1 regent 2026-11-10T10:00:00Z "Add ping"
{ printf '# my projects\n\n'
  printf '%s\t%s\n' "$S/alpha" 1 "relative/path" 2 "$S/beta" 0 "$S/missing" 3 "$T/notproj" 4 "$S/alpha" 5
  printf '%s\n' "no-priority-here"; } >> "$PF"
all
expect_code 2
expect_has "ERROR $PF:4 'relative/path' is not an absolute path"
expect_has "ERROR $PF:5 priority '0' is not 1-9"
expect_has "ERROR $PF:6 '$S/missing' is not a directory"
expect_has "ERROR $PF:7 '$T/notproj' is not an SDD project"
expect_has "ERROR $PF:8 '$S/alpha' is listed twice (first on line 3)"
expect_has "ERROR $PF:9 expected <absolute path> <TAB> <priority 1-9>"
expect_eq "$(calls)" 0
expect_eq "$(writes)" 0

name="two projects with the same directory name: an ERROR naming both lines; tick, status, report, schedule --all exit 2"
fresh; proj alpha; mkdir -p "$S/other/alpha/ai/docs"
listed alpha 1; printf '%s\t2\n' "$S/other/alpha" >> "$PF"
all
expect_code 2
expect_has "ERROR $PF:2 '$S/other/alpha' has the directory name 'alpha' of line 1 — lines 1 and 2 would share their spend"
expect_eq "$(calls)" 0
for c in "status --all" "report --all" "schedule print --all"; do
  ap "$T" $c
  expect_code 2
  expect_has "has the directory name 'alpha' of line 1"
done

name="spaces in place of the TAB, a trailing slash, comments: valid"
fresh; proj alpha
printf '# one\n%s/   3\n' "$S/alpha" >> "$PF"
all
expect_code 10
expect_has "== alpha (priority 3): $S/alpha"
expect_has "ALL 10 projects=1 candidates=0 winner=- picked=- step=-"

# ================================================================== the order of the candidates
name="project priority: two new issues → the one of the priority-1 project, one step in all"
fresh; proj alpha; proj beta
issue alpha 1 regent 2026-11-01T10:00:00Z "Older issue"
issue beta 7 regent 2026-11-10T10:00:00Z "Newer issue"
listed alpha 2; listed beta 1
all
expect_code 0
expect_has "ALL 0 projects=2 candidates=2 winner=beta picked=7 step=propose"
expect_eq "$(calls)" 1
expect_eq "$(called_in beta)" 1
expect_eq "$(labels_of alpha 1)" "regent"
expect_eq "$(labels_of beta 7)" "regent,regent-working"
grep -q "^.* \* ALL 0 projects=2 candidates=2 winner=beta" "$H/ticks.log" && ok || bad "the ALL line in ticks.log"
grep -q " beta PICK 7 propose" "$H/ticks.log" && ok || bad "the winner's PICK line in ticks.log"
grep -q " alpha PICK " "$H/ticks.log" && bad "a PICK line of the project that did not run" || ok

name="one step per tick: the next tick finishes the work in flight (spec-review), the one after takes the other project"
all
expect_code 0
expect_has "winner=beta picked=7 step=spec-review"
expect_eq "$(calls)" 1
all
expect_code 0
expect_has "winner=alpha picked=1 step=propose"
expect_eq "$(calls)" 2

name="an issue in flight in a priority-9 project beats a new issue in a priority-1 project"
fresh; proj alpha; proj gamma
issue alpha 3 regent,priority:high 2026-11-01T10:00:00Z "New and urgent"
issue gamma 5 regent,regent-working 2026-11-12T10:00:00Z "Ping"
inflight gamma 5-ping Approved 0 2
listed alpha 1; listed gamma 9
all
expect_code 0
expect_has "candidate: 5 apply"
expect_has "(in flight)"
expect_has "winner=gamma picked=5 step=apply"
expect_eq "$(called_in gamma)" 1
expect_eq "$(called_in alpha)" 0

name="same project priority: the issue's priority label, then the oldest"
fresh; proj alpha; proj beta
issue alpha 1 regent 2026-11-01T10:00:00Z "Old, no priority"
issue beta 2 regent,priority:high 2026-11-12T10:00:00Z "New, high"
listed alpha 5; listed beta 5
all
expect_has "winner=beta picked=2"
fresh; proj alpha; proj beta
issue alpha 1 regent 2026-11-12T10:00:00Z "Newer"
issue beta 2 regent 2026-11-01T10:00:00Z "Older"
listed alpha 5; listed beta 5
all
expect_has "winner=beta picked=2"

name="an idle chore of one project does not beat a runnable issue of another"
fresh; proj alpha "idle.chores = stale"; proj beta
issue beta 4 regent 2026-11-12T10:00:00Z "Real work"
listed alpha 1; listed beta 8
all
expect_code 0
expect_has "candidate: chore-stale stale est=0.00 (idle)"
expect_has "winner=beta picked=4 step=propose"
expect_not "Regent: files changed outside the cycle"

# ================================================================== gates per project
name="a project outside its window is skipped; the other one runs"
fresh; proj alpha "schedule.window = 01:00-02:00"; proj beta
issue alpha 1 regent 2026-11-01T10:00:00Z "Night only"
issue beta 2 regent 2026-11-12T10:00:00Z "Any time"
listed alpha 1; listed beta 2
all
expect_code 0
expect_has "INFO outside the window 01:00-02:00"
expect_has "winner=beta picked=2"
expect_eq "$(labels_of alpha 1)" "regent"

name="every gate closed → exit 11 (disabled, outside the window)"
fresh; proj alpha "enabled = false"; proj beta "schedule.window = 01:00-02:00"
issue beta 2 regent 2026-11-12T10:00:00Z "Any time"
listed alpha 1; listed beta 2
all
expect_code 11
expect_has "ALL 11 projects=2 candidates=0"

name="a config error in one project: reported, the other one runs"
fresh; proj alpha "bogus.key = 1"; proj beta
issue beta 2 regent 2026-11-12T10:00:00Z "Any time"
listed alpha 1; listed beta 2
all
expect_code 0
expect_has "unknown key 'bogus.key'"
expect_has "winner=beta"

name="the kill switch stops every project"
fresh; proj alpha; listed alpha 1
issue alpha 1 regent 2026-11-01T10:00:00Z "Add ping"
mkdir -p "$H"; echo stopped > "$H/STOP"
all
expect_code 11
expect_eq "$(calls)" 0

name="a shadow project is never the real step; its shadow tick still runs"
fresh; proj alpha "mode = shadow"; proj beta
issue alpha 1 regent 2026-11-01T10:00:00Z "Shadow work"
issue beta 2 regent 2026-11-12T10:00:00Z "Real work"
listed alpha 1; listed beta 2
all
expect_code 0
expect_has "winner=beta picked=2"
expect_eq "$(calls)" 1
expect_eq "$(called_in beta)" 1
expect_eq "$(labels_of alpha 1)" "regent"
grep -q "PICK 1 propose" "$H"/shadow/alpha-*/shadow.log 2>/dev/null && ok || bad "no PICK in alpha's shadow.log"

# ================================================================== budgets
name="the shared five-hour budget (env file) blocks every project: exit 12, no session"
fresh; proj alpha; proj beta
issue alpha 1 regent 2026-11-01T10:00:00Z "A"
issue beta 2 regent 2026-11-12T10:00:00Z "B"
listed alpha 1; listed beta 2
printf 'REGENT_BUDGET_FIVE_HOUR_USD=5\n' > "$ENVF"
mkdir -p "$H"; spend other 4.50
all
expect_code 12
expect_eq "$(calls)" 0
expect_has "ALL 12 projects=2 candidates=0"
expect_has "remaining=0.50"

name="the same spend under the projects' own budgets (no env value): a step runs"
: > "$ENVF"
all
expect_code 0
expect_has "remaining=95.50"

name="the weekly budget from the env file overrides budget.weekly_usd; the limits command names it"
fresh; proj alpha; listed alpha 1
issue alpha 1 regent 2026-11-01T10:00:00Z "A"
printf 'REGENT_BUDGET_WEEKLY_USD=3\n' > "$ENVF"
all
expect_code 12
ap "$S/alpha" limits
expect_has 'of $3 (budgets: budget.five_hour_usd, REGENT_BUDGET_WEEKLY_USD'

name="a global budget that is not an amount: every project exits 2"
printf 'REGENT_BUDGET_WEEKLY_USD=lots\n' > "$ENVF"
all
expect_code 2
expect_has "ERROR REGENT_BUDGET_WEEKLY_USD 'lots' is not an amount in USD"
expect_eq "$(calls)" 0

name="budget.per_step_usd stays per project: the winner's own cap goes to the session"
fresh; proj alpha "budget.per_step_usd = 3"; proj beta "budget.per_step_usd = 5"
issue alpha 1 regent 2026-11-01T10:00:00Z "A"
issue beta 2 regent 2026-11-12T10:00:00Z "B"
listed alpha 1; listed beta 2
all
grep '^ARGS' "$T/claude.calls" | grep -q -- '--max-budget-usd 3.00' && ok || bad "alpha's session without --max-budget-usd 3.00"
all; all
grep '^ARGS' "$T/claude.calls" | tail -n 1 | grep -q -- '--max-budget-usd 5.00' && ok || bad "beta's session without --max-budget-usd 5.00"

# ================================================================== the expiring window (limits.expire, E14)
name="tick --all with limits.expire = step: no prepare half writes the marker"
fresh; proj alpha "limits.expire = step" "autonomy = mr"; proj beta "limits.expire = step" "autonomy = mr"
issue alpha 1 regent 2026-11-01T10:00:00Z "Older issue"
issue beta 7 regent 2026-11-10T10:00:00Z "Newer issue"
listed alpha 2; listed beta 1
# five_hour at 90 % (stop 85), its reset 20 min ahead; seven_day at 10 %
printf '{"written":%s,"five_hour":{"used_percentage":90,"resets_at":%s},"seven_day":{"used_percentage":10,"resets_at":%s}}\n' \
  "$((NOW - 60))" "$((NOW + 1200))" "$((NOW + 86400))" > "$S/limits.json"
ap "$S/alpha" tick --all-prepare
expect_code 0
expect_has "PICK 1 propose est=4.00 remaining=100.00 size=M type=feature autonomy=mr max_size=M expire=step"
expect_has "CANDIDATE"
[ -e "$H/expire.used" ] && bad "a prepare half wrote the marker" || ok
name="… the prepare half leaves a human.tsv with idle = 0 (a candidate was found)"
awk -F '\t' 'NR == 1 { exit !($5 == "0") }' "$H"/alpha-*/human.tsv && ok || bad "no human.tsv with idle 0 after the prepare half: $(cat "$H"/alpha-*/human.tsv 2>&1)"
name="… the winner's run half writes one marker; one step in all"
all
expect_code 0
expect_has "ALL 0 projects=2 candidates=2 winner=beta picked=7 step=propose"
expect_has "INFO expire: the extra step past the five-hour stop"
expect_eq "$(printf '%s\n' "$out" | grep -c 'INFO expire:')" 1
expect_eq "$(calls)" 1
expect_eq "$(wc -l < "$H/expire.used" | tr -d ' ')" 1
expect_eq "$(cut -f1 "$H/expire.used")" "$((NOW + 1200))"
grep -q " beta PICK 7 propose .* expire=step$" "$H/ticks.log" && ok || bad "the winner's PICK line without expire=step"
name="… the next tick --all of the same reset: the allowance is used — exit 12, no session"
all
expect_code 12
expect_eq "$(calls)" 1

# ================================================================== the global lock
name="the global lock: a second tick --all exits 11 while one runs"
fresh; proj alpha; listed alpha 1
issue alpha 1 regent 2026-11-01T10:00:00Z "A"
mkdir -p "$H/all.lock"; printf 'otherhost 4242 %s\n' "$NOW" > "$H/all.lock/owner"
all
expect_code 11
expect_has "INFO locked by otherhost pid 4242"
expect_eq "$(calls)" 0
[ -d "$H/all.lock" ] && ok || bad "the other tick's lock was removed"

name="a stale global lock (older than 6 h) is taken over and released"
printf 'otherhost 4242 %s\n' $((NOW - 30000)) > "$H/all.lock/owner"
all
expect_code 0
expect_has "WARN  stale lock removed"
[ -d "$H/all.lock" ] && bad "the lock stayed after the tick" || ok

# ================================================================== select --print
name="select --print: one TSV line — class, priority rank, created, key, step, estimate"
fresh; proj alpha; listed alpha 1
issue alpha 1 regent 2026-11-01T10:00:00Z "Older"
issue alpha 2 regent,priority:high 2026-11-12T10:00:00Z "Urgent"
ap "$S/alpha" select --print
expect_code 0
expect_eq "$(printf '%s\n' "$out" | grep -v '^PICK\|^SKIP\|^INFO')" "1${TAB}1${TAB}2026-11-12T10:00:00Z${TAB}2${TAB}propose${TAB}4.00"

name="select --print writes nothing: no tracker write, no claim, no file in the autopilot home, no git change"
fresh; proj alpha "archive = mr"; listed alpha 1
issue alpha 5 regent,regent-working 2026-11-12T10:00:00Z "Ping"
inflight alpha 5-ping Draft 0 2
jq '.comments += [{key: "5", author: "bot", created: "2026-11-16T10:00:00Z", body: "Regent autopilot: needs a person (`propose`)"},
                  {key: "5", author: "alice", created: "2026-11-16T11:00:00Z", body: "Use /ping"}]' "$S/alpha.json" > "$S/x" && mv "$S/x" "$S/alpha.json"
jq '(.issues[] | select(.key == "5") | .labels) = ["regent"]' "$S/alpha.json" > "$S/x" && mv "$S/x" "$S/alpha.json"
# an issue in review and a new commit on origin: a tick would git fetch to check the sync — select --print does not
issue alpha 6 regent,regent-review 2026-11-11T10:00:00Z "In review"
git clone -q "$S/alpha.git" "$S/other" 2>/dev/null && echo x > "$S/other/x" && git -C "$S/other" add x && git -C "$S/other" commit -q -m x && git -C "$S/other" push -q origin master 2>/dev/null
before=$( (cd "$H" && find . | sort); git -C "$S/alpha" for-each-ref; ls -a "$H"/alpha-*/wt/5-ping/.autopilot; md5 -q "$S/alpha.json" 2>/dev/null || md5sum "$S/alpha.json")
out2=""
ap "$S/alpha" select --print
expect_code 0
# a Draft with answers in its comments goes back to propose — read, not written
expect_eq "$(printf '%s\n' "$out" | grep "^0$TAB" | cut -f4,5)" "5${TAB}propose"
after=$( (cd "$H" && find . | sort); git -C "$S/alpha" for-each-ref; ls -a "$H"/alpha-*/wt/5-ping/.autopilot; md5 -q "$S/alpha.json" 2>/dev/null || md5sum "$S/alpha.json")
expect_eq "$after" "$before"
expect_eq "$(writes)" 0
expect_eq "$(calls)" 0
[ -f "$H"/alpha-*/wt/5-ping/.autopilot/answers.md ] && bad "answers.md written" || ok

name="select --print: nothing runnable → no line, exit 10; nothing fits → exit 12"
fresh; proj alpha; listed alpha 1
ap "$S/alpha" select --print
expect_code 10
expect_eq "$(printf '%s\n' "$out" | grep -c "$TAB" | tr -d ' ')" 0
issue alpha 1 regent 2026-11-01T10:00:00Z "A"
mkdir -p "$H"; spend other 99
ap "$S/alpha" select --print
expect_code 12

# ================================================================== status --all, report --all
name="status --all: every project, its candidate and the order now"
fresh; proj alpha; proj beta
issue alpha 1 regent 2026-11-01T10:00:00Z "A"
issue beta 2 regent,regent-working 2026-11-12T10:00:00Z "Ping"
inflight beta 2-ping Approved 0 2
listed alpha 1; listed beta 2
printf 'REGENT_BUDGET_FIVE_HOUR_USD=40\n' > "$ENVF"
ap "$T" status --all
expect_code 0
expect_has "projects file: $PF"
expect_has "tick --all lock: free"
expect_has "five hours \$40 (REGENT_BUDGET_FIVE_HOUR_USD, every project)"
expect_has "== alpha (priority 1): $S/alpha"
expect_has "   enabled: true"
expect_has "  1. beta 2 apply"
expect_has "  2. alpha 1 propose"
expect_eq "$(writes)" 0

name="report --all: one report, a section per project"
ap "$T" report --all
expect_code 0
expect_has "# Regent autopilot · every project of"
expect_has "## Regent autopilot · alpha · window"
expect_has "## Regent autopilot · beta · window"

name="tick, status, report keep working in a project without --all"
ap "$S/alpha" status --tracker
expect_code 0
expect_has "issue 1: type=feature"

# ================================================================== per-project env files (H2)
# apf <dir> <args…>: as ap, but the tracker token comes from the env files only
apf() {
  local d=$1; shift
  out=$(cd "$d" && env -u REGENT_TRACKER_TOKEN PATH="$T/bin:$PATH" REGENT_AUTOPILOT_HOME="$H" REGENT_LIMITS_FILE="$S/limits.json" \
    REGENT_AUTOPILOT_ENV="$ENVF" REGENT_AUTOPILOT_NOW="$NOW" REGENT_AUTOPILOT_HOST=hostA REGENT_AUTOPILOT_PROJECTS="$PF" \
    REGENT_AUTOPILOT_USAGE_TSV="$S/usage.tsv" FAKE_DIR="$FAKE_DIR" "$BASH" "$AP" "$@" 2>&1)
  code=$?
}
# tokens_of <repo>: the distinct bearer tokens of that repository's calls
tokens_of() { awk -v r="$1" '$1 == "AUTH" && $2 == r { print $3 }' "$S/curl.log" | sort -u | paste -sd, -; }

name="two projects with their own env files: each project's tracker calls carry its own token, no session sees one"
fresh; proj alpha; proj beta
issue alpha 1 regent 2026-11-01T10:00:00Z "A"
issue beta 2 regent 2026-11-12T10:00:00Z "B"
listed alpha 1; listed beta 2
printf 'REGENT_TRACKER_TOKEN=tok-global\n' > "$ENVF"
mkdir -p "$S/autopilot.d"
printf 'REGENT_TRACKER_TOKEN=tok-alpha\n' > "$S/autopilot.d/alpha.env"
printf 'REGENT_TRACKER_TOKEN=tok-beta\n' > "$S/autopilot.d/beta.env"
chmod 600 "$S/autopilot.d/alpha.env" "$S/autopilot.d/beta.env"
apf "$T" tick --all
expect_code 0
expect_has "winner=alpha picked=1 step=propose"
expect_eq "$(tokens_of alpha)" tok-alpha
expect_eq "$(tokens_of beta)" tok-beta
grep -q '^ENV tracker=unset ' "$T/claude.calls" && ok || bad "the session saw a tracker token: $(grep '^ENV' "$T/claude.calls")"
grep -q 'tok-' "$T/claude.calls" && bad "a token reached the session" || ok
name="… status --all from another directory: each project's own token too"
: > "$S/curl.log"
apf "$T" status --all
expect_code 0
expect_has "budgets: five hours budget.five_hour_usd of each project · weekly budget.weekly_usd of each project"
expect_eq "$(tokens_of alpha)" tok-alpha
expect_eq "$(tokens_of beta)" tok-beta
name="… a project without its own file takes the global token"
rm -f "$S/autopilot.d/beta.env"; : > "$S/curl.log"
apf "$S/beta" status --tracker
expect_eq "$(tokens_of beta)" tok-global

# ================================================================== a project with its own SDD directory
name="SDD directory: a project with dir=sdd in .claude/regent.conf next to one on ai — each resolves its own"
fresh; proj alpha; PROJ_SD=sdd proj gamma
issue alpha 1 regent 2026-11-10T10:00:00Z "A"
issue gamma 2 regent 2026-11-01T10:00:00Z "G"
listed alpha 1; listed gamma 1
AP_ENV="REGENT_SDD_DIR=" all
expect_code 0
expect_has "winner=gamma picked=2 step=propose"
grep -q '^ENV .* sdd=sdd$' "$T/claude.calls" && ok || bad "the session's SDD directory: $(grep '^ENV' "$T/claude.calls")"
wtg=$(ls -d "$H"/gamma-*/wt/* 2>/dev/null | head -n 1)
[ -f "$wtg/sdd/changes/${wtg##*/}/proposal.md" ] && ok || bad "no proposal under sdd/changes/ in $wtg"
[ -e "$wtg/ai" ] && bad "an ai/ directory in the worktree of gamma" || ok
name="… the next ticks: gamma's draft is in review (spec-review), then alpha proposes under ai/"
all
expect_code 0
expect_has "winner=gamma picked=2 step=spec-review"
all
expect_code 0
expect_has "winner=alpha picked=1 step=propose"
grep -q '^ENV .* sdd=ai$' "$T/claude.calls" && ok || bad "alpha's session got another SDD directory: $(grep '^ENV' "$T/claude.calls")"
name="… gamma without its sdd/docs/ is no SDD project (the projects file check resolves each project's directory)"
mv "$S/gamma/sdd/docs" "$S/gamma/sdd/docs-off"
all
expect_code 2
expect_has "ERROR $PF:2 '$S/gamma' is not an SDD project (no sdd/docs/"
mv "$S/gamma/sdd/docs-off" "$S/gamma/sdd/docs"

echo "autopilot-multi.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
