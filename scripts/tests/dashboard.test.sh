#!/usr/bin/env bash
# Tests for scripts/dashboard.sh — fixtures in a temp directory, no network, no browser.
# Usage: bash scripts/tests/dashboard.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
# never the machine's fetched price list (scripts/pricing-fetch.sh): the shipped one, the same everywhere
export REGENT_PRICING_FETCH=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
HERE=$(cd "$(dirname "$0")" && pwd)
DASH="$HERE/../dashboard.sh"
TEMPLATE="$HERE/../../templates/dashboard.html"
PAGE_LIB="$HERE/../../templates/dashboard-lib.js"
# the script files of the page, copied next to index.html (PAGE_FILES of dashboard.sh)
TPL="$HERE/../../templates"
PAGE_FILES="dashboard-lib.js dashboard-insights.js dashboard-specs.js"
# every page file in board directory $1 equals the plugin's
pages_ok() { for f in $PAGE_FILES; do cmp -s "$TPL/$f" "$1/$f" || return 1; done; }
T=$(mktemp -d "${TMPDIR:-/tmp}/dashboard-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
P="$T/p"
O="$T/out"
pass=0
fail=0
name=""
out=""
code=0

run() { out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" "$@" 2>&1); code=$?; }
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qE -- "$1" && ok || bad "missing from output: $1"; }
data_has()    { grep -qF -- "$1" "$O/data.js" && ok || bad "missing from data.js: $1"; }
data_not()    { if grep -qF -- "$1" "$O/data.js"; then bad "unexpected in data.js: $1"; else ok; fi; }
g() { git -C "$P" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
sum() { cksum < "$O/data.js"; }
# owner-only (no group/other bits); NTFS under Git Bash has no such modes — skipped there
private() {
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ok; return ;; esac
  for f in "$@"; do
    m=$(ls -ld "$f" 2>/dev/null | cut -c5-10)
    [ "$m" = ------ ] || { bad "readable by others: $(ls -ld "$f" 2>&1)"; return; }
  done
  ok
}

mkdir -p "$P"
name="no ai/ directory"
run --out "$O"; expect_code 2; expect_has '^ERROR no ai/ directory'

name="wrong usage"
mkdir -p "$P/ai/changes" "$P/ai/docs"
run --watch 0; expect_code 2
run --bogus; expect_code 2

# --- fixture: a change per stage + an archived one --------------------------------------------
C="$P/ai/changes"
mkdir -p "$P/ai/specs" "$C/draft-one" "$C/doing/specs" "$C/done-one" "$C/archive/2026-01-02-old-change" "$P/src"
cat > "$P/ai/specs/auth.md" <<'EOF'
# Spec: auth

### REQ-001: Login

- AC-1: correct password logs in
EOF
printf '| Status | Draft |\n' > "$C/draft-one/proposal.md"
printf '| Status | Approved |\n| Type | feature |\n' > "$C/doing/proposal.md"
printf '# Design\n\n## Affected Files\n\n- `src/app.js`\n' > "$C/done-one/design.md"
printf '| Status | Approved |\n' > "$C/done-one/proposal.md"
A="$C/archive/2026-01-02-old-change"
printf '| **Status** | `Approved` |\n| Type | bugfix |\n| Ticket | KEY-7 |\n| Created | 2025-12-20 |\n\n### Summary\n\nFix the "login" loop\n' > "$A/proposal.md"
printf -- '- [x] T-01: fix\n- [ ] T-02: docs\n```\n- [x] T-99: inside a code block\n```\n---\nTotal: 2 tasks | Size: S\n' > "$A/tasks.md"
printf 'Verdict: PASS\nDate: 2026-01-01\n\n| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | ✅ |\n| 2 | Spec Compliance | ❌ AC-2 — the fail-safe is okay |\n| 3 | Code Review | 🟡 BLOCKED-ish, then FAIL |\n| 4 | Security | failing (no marker) |\n| 5 | Smoke | 🔴 down |\n\n## Re-verify\n\n| # | Stage | Status |\n|---|---|---|\n| 2 | Spec Compliance | PASS |\n| 5 | Smoke | fail |\n' > "$A/verification.md"
printf '# Usage: old-change\n\n| Field | Value |\n|-------|-------|\n| Cost USD | 1.50 |\n| Active seconds | 900 |\n| Regent | 1.4.0/1.5.0 |\n\n## Runs\n\n| Started | Command | Regent | Active | Prompts | Calls | Input | Cache write | Cache read | Output | Cost |\n|---|---|---|---|---|---|---|---|---|---|---|\n| 2025-12-20 10:00 | `/regent:propose` | 1.4.0 | 5m | 2 | 10 | 1k | 2k | 3k | 4k | $0.50 |\n| 2025-12-21 10:00 | `/regent:verify` | 1.5.0 | 5m | 2 | 10 | 1k | 2k | 3k | 4k | $0.70 + ? |\n| 2025-12-22 10:00 | `/regent:verify` | 1.5.0 | 1m | 1 | 3 | 1k | 2k | 3k | 4k | $0.30 |\n\n## By model, effort and agent\n\n| Command | Model | Effort | Agent | Calls | Input | Cache write | Cache read | Output | Cost |\n|---|---|---|---|---|---|---|---|---|---|\n| `/regent:propose` | claude-opus-5-5 | high | main | 10 | 1k | 2k | 3k | 4k | $9.99 |\n' > "$A/usage.md"
printf 'say "quoted" back\\slash </script>\r\nsecond line\r\n' > "$C/doing/specs/auth.md"
echo 'v1' > "$P/src/app.js"
g init -q; g add -A; g commit -q -m "feat: start"
h=$(git -C "$P" rev-parse --short HEAD)
full=$(git -C "$P" rev-parse HEAD)
printf -- '- [x] T-01: [BE] Login — REQ-001/AC-1 — verification: test ✅ (commit: %s · tests: t.js)\n- [ ] T-02: [FE] Form — no REQ: UI — verification: e2e\n' "$h" > "$C/doing/tasks.md"
printf -- '- [x] T-01: Login — REQ-001 — verification: test ✅ (commit: %s · tests: t.js)\n' "$h" > "$C/done-one/tasks.md"
printf 'Verdict: PASS\nDate: 2026-11-10\nCommit HEAD: %s\n' "$h" > "$C/done-one/verification.md"

name="board written"
run --out "$O"; expect_code 0; expect_has '^Board: .*index\.html$'
cmp -s "$TEMPLATE" "$O/index.html" && ok || bad "index.html differs from templates/dashboard.html"
pages_ok "$O" && ok || bad "a page file ($PAGE_FILES) missing next to index.html or different from templates/"
head -c 80 "$O/data.js" | grep -q '^window.regentActive||location.reload();window.regentBoard({"generated":"' && ok || bad "data.js does not start with the reload guard for a page older than active/ and the regentBoard call"
tail -c 4 "$O/data.js" | grep -q '});' && ok || bad "data.js does not end with });"

name="board files are private to the user (active/ and archive/ hold the full spec text)"
private "$O" "$O/data.js" "$O/index.html" "$O/dashboard-lib.js" "$O/dashboard-specs.js" "$O/active" "$O/active/doing.js" "$O/archive" "$O/archive/2026-01-02-old-change.js" "$O/specs" "$O/specs/auth.js"

name="active change: a summary in data.js — every field of the card, no file content"
data_has '{"name":"draft-one","dir":"draft-one","place":"active","archived":"","updated":"'
data_has ',"drift":0,"health":[3,1],"preflight":[0,0],"overlap":[],"type":"","status":"Draft","ticket":"","created":"","size":"","done":0,"total":0,"verdict":"","vdate":"","summary":"","origin":"","proposal":1,"verification":0,"todo":"","layers":[],"vruns":0,"stages":[],"vfail":[],"reqs":{}}'
data_has '"type":"feature","status":"Approved","ticket":"","created":"","size":"","done":1,"total":2,"verdict":"","vdate":"","summary":"","origin":"","proposal":1,"verification":0,"todo":"T-02","layers":[["BE",1,1],["FE",0,1]],"vruns":0,"stages":[],"vfail":[],"reqs":{"REQ-001":"t"}}'
data_has '"done":1,"total":1,"verdict":"PASS","vdate":"2026-11-10","summary":"","origin":"","proposal":1,"verification":1,"todo":"","layers":[["BE",1,1]],"vruns":0,"stages":[],"vfail":[],"reqs":{"REQ-001":"t"}}'
data_not '"name":"old-change","dir":"2026-01-02-old-change","place"'
data_not '"files"'
data_not 'second line'
data_not 'Affected Files'

name="active change: its files and task commits in active/<dir>.js, the signature of each file in data.js"
AD="$O/active/doing.js"
head -n 1 "$AD" 2>/dev/null | grep -q '^window\.regentActive("doing",{"commits":"' && ok || bad "missing or malformed $AD"
tail -c 4 "$AD" 2>/dev/null | grep -q '});' && ok || bad "$AD does not end with });"
grep -qF '["specs/auth.md","say \"quoted\" back\\slash </script>\nsecond line"]' "$AD" && ok || bad "$AD: no specs/auth.md"
grep -qF '["design.md","# Design' "$O/active/done-one.js" && ok || bad "active/done-one.js: no design.md"
[ "$(ls "$O/active" | tr '\n' ' ')" = "doing.js done-one.js draft-one.js " ] && ok || bad "active/: $(ls "$O/active" | tr '\n' ' ')"
[ ! -e "$O/.active.new" ] || [ -z "$(ls -A "$O/.active.new")" ] && ok || bad "files left in .active.new"
for d in doing done-one draft-one; do
  data_has "\"$d\":\"$(cksum < "$O/active/$d.js" | cut -d' ' -f1)\""
done
grep -qE '"sigs":\{"doing":"[0-9]+","done-one":"[0-9]+","draft-one":"[0-9]+"\},"ssigs":\{"auth":"[0-9]+"\},"archive":' "$O/data.js" && ok || bad "data.js: no sigs of the active files and the main specs"

name="archived change: a summary in data.js, its files in archive/<dir>.js"
data_has '"archive":[{"name":"old-change","dir":"2026-01-02-old-change","archived":"2026-01-02","type":"bugfix","status":"Approved","ticket":"KEY-7","created":"2025-12-20","size":"S","done":1,"total":2,"verdict":"PASS","vdate":"2026-01-01","summary":"Fix the \"login\" loop","cost":"1.50","active":"900","regent":"1.4.0/1.5.0","vruns":2,"vfail":[[1,2,"Spec Compliance"],[1,5,"Smoke"],[2,5,"Smoke"]],"cmdcost":[["propose",1,0.50],["verify",2,1.00]],"why":"","reqs":{}}]'
data_has "$(printf '"usage":"P\t2026-11-03"')"
data_not 'inside a code block'
D="$O/archive/2026-01-02-old-change.js"
head -c 52 "$D" 2>/dev/null | grep -qF 'window.regentArchive("2026-01-02-old-change",{"commi' && ok || bad "missing or malformed $D"
grep -qF '["tasks.md","- [x] T-01: fix' "$D" && ok || bad "$D: no tasks.md"
data_has '"index":"auth: REQ-001 Login (AC: 1)"'
data_not "$(printf '\r')"

name="main specs: one file per domain in specs/<domain>.js, its signature in data.js, rewritten only when the spec changed"
SP="$O/specs/auth.js"
[ "$(ls "$O/specs" | tr '\n' ' ')" = "auth.js " ] && ok || bad "specs/: $(ls "$O/specs" | tr '\n' ' ')"
head -n 1 "$SP" | grep -qF 'window.regentSpec("auth","# Spec: auth\n\n### REQ-001: Login\n\n- AC-1: correct password logs in");' && ok || bad "$SP: $(head -c 200 "$SP")"
data_has "\"ssigs\":{\"auth\":\"$(cksum < "$SP" | cut -d' ' -f1)\"}"
data_not '### REQ-001'
[ ! -e "$O/.specs.new" ] || [ -z "$(ls -A "$O/.specs.new")" ] && ok || bad "files left in .specs.new"
echo '// kept' >> "$SP"
run --out "$O"; grep -q '^// kept' "$SP" && ok || bad "specs/auth.js rewritten without a change"
mkdir -p "$P/ai/specs/extra"; printf '# Spec: pay\n\n## History\n' > "$P/ai/specs/pay.md"
run --out "$O"; [ "$(ls "$O/specs" | tr '\n' ' ')" = "auth.js pay.js " ] && grep -q '^// kept' "$SP" && ok || bad "specs/ after pay.md came: $(ls "$O/specs" | tr '\n' ' ')"
data_has '"ssigs":{"auth":"'
grep -qE '"ssigs":\{"auth":"[0-9]+","pay":"[0-9]+"\}' "$O/data.js" && ok || bad "data.js: no signature of pay.md (a spec with no requirement)"
rm -f "$P/ai/specs/pay.md"; rmdir "$P/ai/specs/extra"
run --out "$O"; [ "$(ls "$O/specs" | tr '\n' ' ')" = "auth.js " ] && ok || bad "specs/pay.js left behind: $(ls "$O/specs" | tr '\n' ' ')"
rm -f "$SP"; run --out "$O"; [ -f "$SP" ] && ok || bad "a removed specs/auth.js not written again"

name="recorded commit resolved to sha, date and subject — with the files of its change"
tab=$(printf '\t')
grep -qF "window.regentActive(\"doing\",{\"commits\":\"$full${tab}" "$AD" && grep -qF "${tab}feat: start\"," "$AD" && ok || bad "$AD: commit of T-01 not resolved"
grep -qF 'window.regentActive("draft-one",{"commits":"","files":[' "$O/active/draft-one.js" && ok || bad "draft-one.js: commits of another change"
data_not 'feat: start'
data_not '"commits"'

name="touched: the modification time of the newest file of an active change (the idle days of its card)"
TZ=UTC touch -t 202601021200 "$C/draft-one/proposal.md"
run --out "$O"; grep -qE '"dir":"draft-one","place":"active","archived":"","updated":"[0-9-]+","touched":1767355200,"drift"' "$O/data.js" && ok || bad "draft-one: touched $(grep -o '"dir":"draft-one"[^{]*"touched":[0-9]*' "$O/data.js")"
mkdir -p "$C/draft-one/specs"; printf '# Delta\n' > "$C/draft-one/specs/x.md"; TZ=UTC touch -t 202601031200 "$C/draft-one/specs/x.md"
run --out "$O"; data_has '"touched":1767441600,'
rm -rf "$C/draft-one/specs"; run --out "$O"; data_has '"touched":1767355200,'

name="no drift right after verification"
data_has '"dir":"done-one","place":"active","archived":"","updated":"'
grep -qE '"dir":"done-one"[^{]*"drift":0' "$O/data.js" && ok || bad "done-one drift should be 0"

name="unchanged data — data.js and the active files not rewritten"
before=$(sum)
echo '// kept' >> "$AD"
run --out "$O"; expect_code 0
[ "$before" = "$(sum)" ] && ok || bad "data.js rewritten without a change"
grep -q '^// kept' "$AD" && ok || bad "active/doing.js rewritten without a change"

name="a file of one change edited — only its active/<dir>.js is rewritten, data.js carries the new signature"
s1=$(cksum < "$O/active/done-one.js" | cut -d' ' -f1)
printf '\nA note that changes no field of the card.\n' >> "$C/done-one/design.md"
run --out "$O"; expect_code 0
s2=$(cksum < "$O/active/done-one.js" | cut -d' ' -f1)
[ "$s1" != "$s2" ] && grep -qF 'changes no field of the card' "$O/active/done-one.js" && ok || bad "active/done-one.js not rewritten"
data_has "\"done-one\":\"$s2\""
data_not "\"done-one\":\"$s1\""
[ "$before" != "$(sum)" ] && ok || bad "data.js kept the old signature"
grep -q '^// kept' "$AD" && ok || bad "active/doing.js rewritten when another change was edited"
g add -A; g commit -q -m "docs: a note in the design"

name="an active file removed from the board — written again"
rm -f "$O/active/draft-one.js"
run --out "$O"; expect_code 0
[ -f "$O/active/draft-one.js" ] && ok || bad "active/draft-one.js not restored"
# the commit above made tasks.md of "doing" tracked: its health lost an error, its file was written again
grep -q '^// kept' "$AD" && bad "active/doing.js kept although the health of the change changed" || ok
echo '// kept' >> "$AD"

name="a change that disappeared — its active/<dir>.js is removed"
mkdir -p "$C/gone-soon"; printf '| Status | Draft |\n' > "$C/gone-soon/proposal.md"
run --out "$O"; expect_code 0
[ -f "$O/active/gone-soon.js" ] && ok || bad "no active/gone-soon.js"
data_has '"name":"gone-soon"'
rm -rf "$C/gone-soon"
run --out "$O"; expect_code 0
[ ! -e "$O/active/gone-soon.js" ] && ok || bad "active/gone-soon.js left behind"
data_not 'gone-soon'
grep -q '^// kept' "$AD" && ok || bad "active/doing.js rewritten when another change came and went"
before=$(sum)

name="page files: a missing or outdated script file of the page is copied again on the next build"
rm -f "$O/dashboard-lib.js" "$O/dashboard-specs.js"
run --out "$O"; expect_code 0
pages_ok "$O" && ok || bad "removed page files not restored"
for f in $PAGE_FILES; do echo '// from an older plugin version' > "$O/$f"; done; echo '<!-- old -->' > "$O/index.html"
run --out "$O"; expect_code 0
pages_ok "$O" && cmp -s "$TEMPLATE" "$O/index.html" && ok || bad "outdated page files not replaced"
[ "$before" = "$(sum)" ] && ok || bad "data.js rewritten when only the page files changed"

name="unchanged archive — archive part not rebuilt"
echo '// cached' >> "$D"
run --out "$O"; expect_code 0
grep -q '^// cached' "$D" && ok || bad "archive rebuilt without a change"

name="a change moved into the archive — archive part rebuilt"
sleep 1
mkdir -p "$C/archive/2026-02-03-next"; printf '| Status | Abandoned |\n' > "$C/archive/2026-02-03-next/proposal.md"
run --out "$O"; expect_code 0
grep -q '^// cached' "$D" && bad "archive not rebuilt" || ok
data_has '{"name":"next","dir":"2026-02-03-next","archived":"2026-02-03","type":"","status":"Abandoned"'
data_has '"summary":"","cost":"","active":"","regent":"","vruns":0,"vfail":[],"cmdcost":[],"why":"","reqs":{}}'

name="the reason of an abandoned change: its ABANDONED row in a History table of the main specs"
sleep 1
printf '\n## History\n\n| Date | Change | Type | Description |\n|---|---|---|---|\n| 2026-02-03 | `next` | feature | ABANDONED: the "vendor" dropped the API |\n| 2026-02-04 | other | feature | ABANDONED |\n' >> "$P/ai/specs/auth.md"
run --out "$O"; expect_code 0
data_has '"cmdcost":[],"why":"the \"vendor\" dropped the API","reqs":{}}'
[ -f "$O/archive/2026-02-03-next.js" ] && ok || bad "missing archive/2026-02-03-next.js"

name="code moved after verification — drift"
echo 'v2' > "$P/src/app.js"; g add -A; g commit -q -m "fix: outside the cycle"
run --out "$O"; expect_code 0
grep -qE '"dir":"done-one"[^{]*"drift":1' "$O/data.js" && ok || bad "done-one drift should be 1"

# --- hook builds -------------------------------------------------------------------------------
B="$T/boards"
hookrun() { out=$(cd "$1" && REGENT_BOARDS="$B" REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --hook "$2" 2>&1); code=$?; }
board() { ls -d "$B"/*/ 2>/dev/null | head -n 1; }

name="hook: no ai/ — nothing, no board"
mkdir -p "$T/plain"
hookrun "$T/plain" turn; expect_code 0
[ -z "$out" ] && ok || bad "hook printed output"
[ -z "$(board)" ] && ok || bad "board written for a project without ai/"

name="hook: ai/ without ai/docs/ (not an SDD project) — nothing, no board"
mkdir -p "$T/ml/ai/models"
hookrun "$T/ml" turn; expect_code 0
[ -z "$out" ] && ok || bad "hook printed output"
[ -z "$(board)" ] && ok || bad "board written for a repo with an unrelated ai/"

name="hook: quiet build at one path per project"
hookrun "$P" start; expect_code 0
[ -z "$out" ] && ok || bad "hook printed output"
D2=$(board)
[ -n "$D2" ] && [ -f "${D2}data.js" ] && [ -f "${D2}index.html" ] && [ -f "${D2}active/doing.js" ] && ok || bad "no board under REGENT_BOARDS"
pages_ok "$D2" && ok || bad "hook build: the page files are not next to index.html"
[ ! -d "${D2}.lock" ] && ok || bad "lock left after the build"

name="hook: a build in progress — request recorded, no second build"
mkdir "${D2}.lock"; s1=$(cksum < "${D2}data.js")
echo "- [ ] T-03: [BE] new — no REQ: x — verification: y" >> "$C/doing/tasks.md"
hookrun "$P" turn; expect_code 0
[ -f "${D2}.pending" ] && ok || bad "no .pending for the running build"
[ "$s1" = "$(cksum < "${D2}data.js")" ] && ok || bad "built despite the lock"
hookrun "$P" start; hookrun "$P" turn
req=$(cat "${D2}.pending" 2>/dev/null)
[ "$req" = full ] && ok || bad "a full build asked for during a build is recorded as '$req', not as full"
rmdir "${D2}.lock"

name="hook: tools throttled to one build per 20 s"
hookrun "$P" turn; expect_code 0
grep -qF 'T-03: [BE] new' "${D2}active/doing.js" && ok || bad "turn build missed the change"
grep -qF '"done":1,"total":3,' "${D2}data.js" && ok || bad "turn build: the summary in data.js missed the new task"
echo "- [ ] T-04: [BE] newer — no REQ: x — verification: y" >> "$C/doing/tasks.md"
hookrun "$P" tool; expect_code 0
grep -qF 'T-04' "${D2}active/doing.js" && bad "tool build ran within 20 s" || ok
echo $(( $(date +%s) - 60 )) > "${D2}.hook-at"
hookrun "$P" tool; expect_code 0
grep -qF 'T-04' "${D2}active/doing.js" && ok || bad "tool build skipped after 20 s"

name="hook script: returns at once, the build finishes in the background"
H="$HERE/../hooks/dashboard-refresh.sh"
rm -rf "$B"
out=$(cd "$T" && printf '{}' | CLAUDE_PROJECT_DIR="$P" REGENT_BOARDS="$B" REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$H" start 2>&1); code=$?
expect_code 0
[ -z "$out" ] && ok || bad "hook script printed output"
i=0; while [ $i -lt 60 ] && ! ls "$B"/*/data.js >/dev/null 2>&1; do sleep 0.5; i=$((i + 1)); done
ls "$B"/*/data.js >/dev/null 2>&1 && ok || bad "no board 30 s after the hook"
pages_ok "$(board)" && ok || bad "hook script: the page files are not next to index.html"
out=$(CLAUDE_PROJECT_DIR="$T/plain" "$BASH" "$H" turn 2>&1); code=$?
expect_code 0
rm -rf "$B"; out=$(CLAUDE_PROJECT_DIR="$T/ml" REGENT_BOARDS="$B" "$BASH" "$H" start 2>&1); code=$?; sleep 1
expect_code 0; [ -z "$(board)" ] && ok || bad "hook script built a board for a repo without ai/docs/"
out=$("$BASH" "$H" 2>&1); code=$?
expect_code 0; expect_has 'usage: <start\|turn\|tool>'

name="hook script: the dashboard switch off — no file, no child process (no build, no price fetch)"
# a plugin root whose dashboard.sh and pricing-fetch.sh only leave a mark: a mark = the hook started a child
R="$T/fakeroot"; mkdir -p "$R/scripts"
for f in dashboard.sh pricing-fetch.sh; do printf 'touch "%s/ran-%s"\n' "$T" "$f" > "$R/scripts/$f"; done
offrun() { rm -rf "$B" "$T"/ran-*; out=$(cd "$T" && env -u REGENT_DASHBOARD -u CLAUDE_PLUGIN_OPTION_DASHBOARD \
  HOME="$T/offhome" CLAUDE_PLUGIN_ROOT="$R" CLAUDE_PROJECT_DIR="$P" REGENT_BOARDS="$B" \
  REGENT_PRICING_CACHE="$T/offcache/pricing.tsv" "$@" "$BASH" "$H" start 2>&1); code=$?; sleep 1; }
offrun
[ -e "$T/ran-dashboard.sh" ] && [ -e "$T/ran-pricing-fetch.sh" ] && ok || bad "control: switch unset, no child started"
for v in REGENT_DASHBOARD=0 CLAUDE_PLUGIN_OPTION_DASHBOARD=false; do
  offrun "$v"; expect_code 0
  [ -z "$out" ] && ok || bad "$v: printed output"
  ls "$T"/ran-* >/dev/null 2>&1 && bad "$v: a child process started: $(ls "$T"/ran-*)" || ok
  [ ! -e "$B" ] && [ ! -e "$T/offcache" ] && [ ! -e "$T/offhome" ] && ok || bad "$v: files written"
done
offrun REGENT_DASHBOARD=1 CLAUDE_PLUGIN_OPTION_DASHBOARD=false
[ -e "$T/ran-dashboard.sh" ] && ok || bad "REGENT_DASHBOARD=1 does not win over the option"
rm -f "$T"/ran-*

name="idle threshold: REGENT_BOARD_IDLE in data.js, 7 by default, a value that is no whole number ignored"
O3="$T/out-idle"
run --out "$O3"; grep -qF '"idle":7,' "$O3/data.js" && ok || bad "no default idle threshold in data.js"
out=$(cd "$P" && REGENT_BOARD_IDLE=3 REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O3" 2>&1)
grep -qF '"idle":3,' "$O3/data.js" && ok || bad "REGENT_BOARD_IDLE=3 not in data.js"
out=$(cd "$P" && REGENT_BOARD_IDLE=0 REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O3" 2>&1)
grep -qF '"idle":0,' "$O3/data.js" && ok || bad "REGENT_BOARD_IDLE=0 (no warning) not in data.js"
for v in abc -2 1.5; do
  out=$(cd "$P" && REGENT_BOARD_IDLE=$v REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O3" 2>&1)
  grep -qF '"idle":7,' "$O3/data.js" && ok || bad "REGENT_BOARD_IDLE=$v: not the default"
done

name="data.js is valid JavaScript"
if command -v node >/dev/null 2>&1; then
  res=$(node -e 'let d; global.window = { regentBoard: (x) => { d = x }, regentActive: () => {} }; require(process.argv[1]);
    const n = d.changes.map(c => c.name).join(",") + "|" + d.archive.map(a => a.name).join(",");
    if (n !== "doing,done-one,draft-one|old-change,next") throw new Error(n); console.log("ok")' "$O/data.js" 2>&1)
  [ "$res" = ok ] && ok || bad "node: $res"
  # a tab that runs the page of an older version (no regentActive) reloads itself instead of reading this layout
  res=$(node -e 'let n = 0; global.window = { regentBoard: () => {} }; global.location = { reload: () => { n++ } }; require(process.argv[1]); console.log(n)' "$O/data.js" 2>&1)
  [ "$res" = 1 ] && ok || bad "node: an older page is not reloaded: $res"
fi

name="active/<dir>.js is valid JavaScript: the files of its change, under the name data.js gives it"
if command -v node >/dev/null 2>&1; then
  res=$(node -e 'let d; const got = {};
    global.window = { regentBoard: (x) => { d = x }, regentActive: (dir, x) => { got[dir] = x } };
    require(process.argv[1] + "/data.js");
    for (const c of d.changes) {
      require(process.argv[1] + "/active/" + c.dir + ".js");
      if (!got[c.dir] || !Array.isArray(got[c.dir].files) || typeof got[c.dir].commits !== "string") throw new Error("active/" + c.dir + ".js");
      if (!/^[0-9]+$/.test(d.sigs[c.dir] || "")) throw new Error("no signature of " + c.dir);
    }
    const f = got.doing.files.map(x => x[0]).join(",");
    if (f !== "proposal.md,tasks.md,specs/auth.md") throw new Error(f); console.log("ok")' "$O" 2>&1)
  [ "$res" = ok ] && ok || bad "node: $res"
fi

name="archived change: the Insights fields of data.js = what the page derives from its files"
if command -v node >/dev/null 2>&1; then
  res=$(node -e '
    const lib = require(process.argv[1] + "/dashboard-lib.js");
    let d; const got = {};
    global.window = { regentBoard: (x) => { d = x }, regentActive: () => {}, regentArchive: (dir, x) => { got[dir] = x } };
    require(process.argv[1] + "/data.js");
    for (const a of d.archive) {
      require(process.argv[1] + "/archive/" + a.dir + ".js");
      const m = lib.model({ name: a.name, dir: a.dir, place: "archive", archived: a.archived, files: got[a.dir].files }, lib.commitMap(""), null);
      const runs = m.usage ? m.usage.runs : [], cmds = [];
      for (const r of runs) { const c = r.cmd.replace(/^\/regent:/, ""), x = cmds.find(y => y[0] === c), v = +String(r.cost).replace(/[^0-9.]/g, "") || 0;
        if (x) { x[1]++; x[2] = +(x[2] + v).toFixed(2); } else cmds.push([c, 1, v]); }
      const a1 = JSON.stringify([a.vruns, a.vfail, a.cmdcost, a.reqs]), a2 = JSON.stringify([m.vruns, m.vfail, cmds, lib.reqsOf(got[a.dir].files)]);
      if (a1 !== a2) throw new Error(a.dir + "\n  data.js: " + a1 + "\n  files:   " + a2);
    }
    console.log("ok")' "$O" 2>&1)
  [ "$res" = ok ] && ok || bad "node: $res"
fi

# --- one parser: the card built from a summary of data.js equals the one the page's own parser builds from the
# files (the side panel uses that one) — fixtures with everything the artifacts may hold -----------------------
name="summary of data.js = the fields the page derives from the files"
P2="$T/p2"; O2="$T/out2"; C2="$P2/ai/changes"
mkdir -p "$P2/ai/docs" "$C2/rich/specs" "$C2/hot" "$C2/empty-proposal" "$C2/no-proposal" "$C2/old-template" "$C2/reverified" "$C2/runsec" "$C2/crlf"
cat > "$C2/rich/proposal.md" <<'EOF'
# Proposal: rich

| Field | Value |
|-------|-------|
| **Status** | `Approved` |
| Type | feature |
| Ticket | KEY-7 |
| Created | 2026-10-01 |

### Summary

<!-- one sentence,
     over two lines -->
Let users "log in" <!-- sso later --> with a password

### What is the problem?

Nobody can log in

## Decisions and assumptions

| Date | Type | Issue | Resolution |
|---|---|---|---|
| 2026-10-02 | DECISION | tokens | JWT |
EOF
cat > "$C2/rich/tasks.md" <<'EOF'
# Tasks: rich

## Setup
- [x] T-01: [DB] Users table — no REQ: schema — verification: migration ✅ (commit: abc1234 · tests: m.sql)
## Slice 1
- [x] T-02: [BE] Login endpoint — REQ-001/AC-1, INV-3 — verification: test ✅ (commit: def5678def · tests: t.js)
- [X] T-03: Session — REQ-002 — verification: test
- [ ] T-14: [FE] Form — no REQ: UI — verification: e2e
  - [ ] nested, without an id
```
- [x] T-99: inside a code block
```
---
Total: 4 tasks | Size: M
EOF
cat > "$C2/rich/verification.md" <<'EOF'
# Verification: rich

Verdict: FAIL
Date: 2026-10-20
Commit HEAD: abc1234def

| # | Stage | Status |
|---|---|---|
| 1 | Tests | ✅ 0 failing |
| 2 | Spec Compliance | ❌ AC-2 "quoted" |
| 3 | Code Review | 🟡 2 |
| 10 | Docs | N/A |

## Issues

| 1 | not a stage | ❌ |

<!--
| # | Stage | Status |
|---|---|---|
| 9 | commented out | ❌ |
-->

## Re-verify after round 1

Verdict: PASS (stages 2-3)

| # | Etap | Status |
|---|---|---|
| 3 | Code Review | ✅ |
| 2 | Spec Compliance | ✅ PASS — 🟡 1 |

| # | Stage | Status |
|---|---|---|

text
EOF
cat > "$C2/rich/specs/auth.md" <<'EOF'
# Spec: auth — Delta for rich

<!--
## ADDED
### REQ-090: commented out
-->

## ADDED

### REQ-002: Session

- AC-1: x

```
## REMOVED
### REQ-091: inside a code block
```

## MODIFIED

### REQ-001: Login

## REMOVED

### REQ-003: Old login

## INVARIANTS

### REQ-092: not a requirement section
EOF
printf '# Proposal: hot\n\n| Field | Value |\n|---|---|\n| Type | bugfix |\n| Status | Draft |\n| Ticket | none |\n| Created | [YYYY-MM-DD] |\n\nOrigin: hotfix hotfix/KEY-1-crash\n\n### Summary\n\n[One sentence]\n' > "$C2/hot/proposal.md"
: > "$C2/empty-proposal/proposal.md"
printf -- '- [ ] first, no id\n- [x] T-02: second\n' > "$C2/no-proposal/tasks.md"
printf '| Status | Approved |\n| Typ | bugfix |\n| Data utworzenia | 2026-09-01 |\n| Ticket | [KEY-123] |\n\n### What is the problem?\n\n  Login loops\n' > "$C2/old-template/proposal.md"
printf -- '- [ ] first, no id\n- [x] T-02: [FE] second\n\nSize: L\n' > "$C2/old-template/tasks.md"
printf '| Status | Approved |\n| Type | refactor |\n' > "$C2/reverified/proposal.md"
printf -- '- [x] T-01: [BE] one\n- [x] T-02: [BE] two\n' > "$C2/reverified/tasks.md"
printf '# Verification\n\n**Verdict:** **PASS**\n**Date:** 2026-11-01\n\n| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | PASS |\nVerdict: note inside the table\n| 2 | Review | WARN |\n' > "$C2/reverified/verification.md"
# the format with a "## Run 1" section: the top header is the latest round, Run 1 keeps its own verdict and date; the
# section adds no run of its own (two stage tables = two runs)
printf '| Status | Approved |\n| Type | refactor |\n' > "$C2/runsec/proposal.md"
printf -- '- [x] T-01: [BE] one\n' > "$C2/runsec/tasks.md"
printf '# Verification: runsec\n\nVerdict: PASS\nDate: 2026-11-19\nCommit HEAD: bbb\n\n## Run 1 — 2026-11-10\n\nVerdict: FAIL\nCommit HEAD: aaa\n\n| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | ✅ |\n| 3 | Code Review | 🔴 x |\n\n### Issues\n- [Stage 3] 🔴 x\n\n## Re-verify 2 — 2026-11-19\n\nVerdict: PASS\nCommit HEAD: bbb\n\n| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | ✅ |\n| 3 | Code Review | ✅ |\n' > "$C2/runsec/verification.md"
printf '| Status | Approved |\r\n| Type | bugfix |\r\n\r\n### Summary\r\n\r\nWindows line ends\r\n' > "$C2/crlf/proposal.md"
mkdir -p "$C2/pf/specs"; printf '| Status | Draft |\n' > "$C2/pf/proposal.md"
# legacy dates: a "Date" row of the proposal (after the header of a decisions table, which is no date) and the
# "Data:" line of the verification header
mkdir -p "$C2/legacy-date" "$C2/legacy-data"
printf '| Status | Approved |\n| Date   | 2026-05-19 |\n\n| Date | Type | Issue | Resolution |\n|---|---|---|---|\n' > "$C2/legacy-date/proposal.md"
printf -- '- [x] T-01: one\n' > "$C2/legacy-date/tasks.md"
printf '# Verification\n\nVerdict: PASS\nData: 2026-05-25\n' > "$C2/legacy-date/verification.md"
printf '| Date | Type | Issue | Resolution |\n|---|---|---|---|\n| Status | Approved |\n| Data | 2026-07-02 |\n' > "$C2/legacy-data/proposal.md"
printf '# Delta\n\n## MODIFIED\n\n### REQ-050: Not in the main specs\n\n- AC-1: x\n' > "$C2/pf/specs/pay.md"
printf -- '- [x] T-01: [BE] one\r\n- [ ] T-02: [DB] two\r\nSize: S\r\n' > "$C2/crlf/tasks.md"
out=$(cd "$P2" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O2" 2>&1); code=$?
expect_code 0
grep -qF '"summary":"Let users \"log in\"  with a password","origin":"","proposal":1,"verification":1,"todo":"T-14","layers":[["DB",1,1],["BE",2,3],["FE",0,1]],"vruns":2,"stages":[[1,"Tests","✅ 0 failing",1],[2,"Spec Compliance","✅ PASS — 🟡 1",2],[3,"Code Review","✅",2],[10,"Docs","N/A",1]],"vfail":[[1,2,"Spec Compliance"]],"reqs":{"REQ-001":"tm:auth","REQ-002":"ta:auth","REQ-003":"r:auth"}}' "$O2/data.js" && ok || bad "rich: summary, layers, verification stages or requirements differ: $(grep -o '"name":"rich"[^}]*}' "$O2/data.js")"
grep -qF '"name":"hot","dir":"hot","place":"active","archived":"","updated":"","touched":' "$O2/data.js" && grep -qF ',"drift":0,"health":[3,1],"preflight":[0,0],"overlap":[],"type":"bugfix","status":"Draft","ticket":"none","created":"[YYYY-MM-DD]"' "$O2/data.js" && grep -qF '"summary":"","origin":"hotfix hotfix/KEY-1-crash","proposal":1,"verification":0,' "$O2/data.js" && ok || bad "hot: origin or raw template values differ: $(grep -o '"name":"hot"[^}]*}' "$O2/data.js")"
grep -qE '"name":"runsec"[^{]*"verdict":"PASS","vdate":"2026-11-19"[^{]*"vruns":2,"stages":\[\[1,"Tests","✅",2\],\[3,"Code Review","✅",2\]\],"vfail":\[\[1,3,"Code Review"\]\]' "$O2/data.js" && ok || bad "runsec: the top header is the verdict and date, two runs, the Run 1 section is no run: $(grep -o '"name":"runsec"[^{]*' "$O2/data.js")"
grep -qE '"name":"legacy-date"[^{]*"created":"2026-05-19"[^{]*"vdate":"2026-05-25"' "$O2/data.js" && ok || bad "legacy-date: the Date row as Created, Data: as the verification Date: $(grep -o '"name":"legacy-date"[^{]*' "$O2/data.js")"
grep -qE '"name":"legacy-data"[^{]*"created":"2026-07-02"' "$O2/data.js" && ok || bad "legacy-data: the Data row after a decisions table header: $(grep -o '"name":"legacy-data"[^{]*' "$O2/data.js")"
if command -v node >/dev/null 2>&1; then
  res=$(node -e '
    const lib = require(process.argv[1] + "/dashboard-lib.js");
    let d; const got = {};
    global.window = { regentBoard: (x) => { d = x }, regentActive: (dir, x) => { got[dir] = x } };
    require(process.argv[1] + "/data.js");
    const pick = (m) => JSON.stringify([m.key, m.name, m.type, m.status, m.ticket, m.created, m.origin, m.summary.replace(/\s+/g, " "), m.done, m.total, m.size,
      m.layers, m.todo, m.hasProposal, m.hasVerification, m.verdict, m.vdate, m.drift, m.health, m.preflight, m.vruns, m.stages, m.vfail, m.stage, m.col, m.flag, m.next, lib.layerText(m), lib.waits(m),
      lib.healthChip(m), lib.activity(m), lib.budgetChip(m), m.overlap && m.overlap.text]);
    const names = [], pf = []; let health = 0;
    for (const c of d.changes) {
      require(process.argv[1] + "/active/" + c.dir + ".js");
      const card = lib.cardModel(c, null), full = lib.model(Object.assign({}, c, { files: got[c.dir].files, checks: got[c.dir].health, pchecks: got[c.dir].preflight }), lib.commitMap(got[c.dir].commits), null);
      if (pick(card) !== pick(full)) throw new Error(c.dir + "\n  data.js: " + pick(card) + "\n  files:   " + pick(full));
      // the requirements and the domains of their deltas: CHANGE_AWK and reqsOf of the page read them alike
      const r1 = JSON.stringify(c.reqs), r2 = JSON.stringify(lib.reqsOf(got[c.dir].files));
      if (r1 !== r2) throw new Error(c.dir + ": reqs\n  data.js: " + r1 + "\n  files:   " + r2);
      // the counts on the card are the lines the panel lists
      const n = (lv) => full.checks.filter(x => x.level === lv).length;
      if (JSON.stringify(c.health) !== JSON.stringify([n("ERROR"), n("WARN")])) throw new Error(c.dir + ": health " + JSON.stringify(c.health) + ", lines " + n("ERROR") + "/" + n("WARN"));
      health += c.health[0] + c.health[1];
      const np = (lv) => full.pchecks.filter(x => x.level === lv).length;
      if (JSON.stringify(c.preflight) !== JSON.stringify([np("ERROR"), np("WARN")])) throw new Error(c.dir + ": preflight " + JSON.stringify(c.preflight) + ", lines " + np("ERROR") + "/" + np("WARN"));
      if (c.preflight[0] + c.preflight[1]) pf.push(c.dir + ":" + (card.preflight ? card.preflight.text : "hidden"));
      names.push(c.name + ":" + card.stage);
    }
    const want = "crlf:apply,empty-proposal:incomplete,hot:hotfix,legacy-data:ready,legacy-date:close,no-proposal:incomplete,old-template:apply,pf:draft,reverified:close,rich:apply,runsec:close";
    if (names.join(",") !== want) throw new Error(names.join(","));
    if (pf.join(",") !== "pf:1 error") throw new Error("preflight: " + pf.join(","));
    if (!health) throw new Error("no fixture with a health line");
    console.log("ok")' "$O2" 2>&1)
  [ "$res" = ok ] && ok || bad "node: $res"
fi

# The page's logic (parsing, stageOf, usage, markdown) is tested in scripts/tests/dashboard-lib.test.js.
name="page: loads dashboard-lib.js before its own script, by a relative path (file://)"
n1=$(grep -n '<script src="dashboard-lib.js"></script>' "$TEMPLATE" | head -n 1 | cut -d: -f1)
n2=$(grep -n '^<script>$' "$TEMPLATE" | head -n 1 | cut -d: -f1)
[ -n "$n1" ] && [ -n "$n2" ] && [ "$n1" -lt "$n2" ] && ok || bad "templates/dashboard.html: no <script src=\"dashboard-lib.js\"> before the inline script"
srcs=$(grep -o '<script src="[^"]*"></script>' "$TEMPLATE" | sed 's/<script src="//; s/".*//' | tr '\n' ' ')
[ "$srcs" = "$PAGE_FILES " ] && ok || bad "templates/dashboard.html loads \"$srcs\", dashboard.sh copies \"$PAGE_FILES\" (the logic first)"
[ "$(grep -c '<script[^>]* src=' "$TEMPLATE")" = 3 ] && ok || bad "templates/dashboard.html loads a script dashboard.sh does not copy"
grep -q "^PAGE_FILES=\"$PAGE_FILES\"$" "$DASH" && ok || bad "PAGE_FILES of dashboard.sh differ from the test's"

name="page: every script parses, the copied dashboard-lib.js defines what the page calls, the panel has its resize handle"
if command -v node >/dev/null 2>&1; then
  res=$(node -e '
    const fs = require("fs"), src = fs.readFileSync(process.argv[1] + "/index.html", "utf8");
    // the inline scripts and the view files (dashboard-insights.js, dashboard-specs.js): one global scope with the lib
    const views = process.argv[2].split(" ").filter(f => f && f !== "dashboard-lib.js").map(f => fs.readFileSync(process.argv[1] + "/" + f, "utf8"));
    const scripts = [...src.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]).concat(views);
    const decl = scripts.join("\n").match(/^(?:function|const|let) ([A-Za-z_$][\w$]*)/gm).map(x => x.split(" ")[1]);
    const dup = decl.filter((n, i) => decl.indexOf(n) !== i);
    if (dup.length) throw new Error("declared twice across the page files: " + dup);
    scripts.forEach(js => new Function(js));
    if (!/id="grip"[^>]*role="separator"/.test(src)) throw new Error("no resize handle");
    const lib = require(process.argv[1] + "/dashboard-lib.js");
    const page = scripts.join("\n"), defined = (n) => new RegExp("^(function|const|let) " + n + "\\b", "m").test(page);
    const twice = Object.keys(lib).filter(defined);  // top-level only: a second declaration breaks the page
    if (twice.length) throw new Error("defined in the page and in dashboard-lib.js: " + twice);
    if (!page.includes("esc(m.health.text)") || !page.includes("esc(x.text)")) throw new Error("health text not escaped");
    const missing = ["esc", "model", "cardModel", "fileState", "commitMap", "usageMap", "md", "inline", "waits", "reason", "currentStages", "insights", "svgStack", "svgRangeBar", "svgShare", "specIndex", "specDomains", "reqChanges", "parseSpec", "ghostCards"].filter(n => typeof lib[n] !== "function" || !page.includes(n + "("));
    if (missing.length) throw new Error("called by the page, not exported by dashboard-lib.js: " + missing);
    // the board view reads summaries: the files and commits of a change are not in data.js any more
    if (/changes\.map\([^)]*=> model\(/.test(page)) throw new Error("the board view builds its cards from files, not from the summaries of data.js");
    for (const n of ["regentBoard", "regentArchive", "regentActive", "regentSpec"]) if (!page.includes("window." + n + " = ")) throw new Error("no window." + n);
    for (const n of ["insightsView", "specsView"]) if (!/^function /m.test(page) || !new RegExp("^function " + n + "\\(", "m").test(views.join("\n"))) throw new Error(n + " is not in a view file");
    console.log(scripts.length ? "ok" : "no scripts");' "$O" "$PAGE_FILES" 2>&1)
  [ "$res" = ok ] && ok || bad "node: $res"
fi

# --- the home page across projects: index.js and index.html in the directory above the boards ---------------------
IX="$T/boards-ix"
Q="$T/q"; mkdir -p "$Q/ai/changes/first" "$Q/ai/docs"; printf '| Status | Draft |\n' > "$Q/ai/changes/first/proposal.md"
ixrun() { (cd "$1" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$2" "${@:3}" >/dev/null 2>&1); }
PP=$(cd "$P" && pwd); QP=$(cd "$Q" && pwd)
ixline() { grep -c "^window.regentIndex({\"dir\":\"$1\",\"project\":\"$2\",\"path\":\"$3\",\"generated\":\"[0-9: -]*\",\"sig\":\"[0-9]*\"});\$" "$IX/index.js" 2>/dev/null; }
name="index: two boards built at the same time — a line each, the page and its logic next to them"
ixrun "$P" "$IX/one" & ixrun "$Q" "$IX/two" & wait
[ "$(ixline one p "$PP")" = 1 ] && [ "$(ixline two q "$QP")" = 1 ] && [ "$(wc -l < "$IX/index.js" | tr -d ' ')" = 2 ] && ok || bad "index.js: $(cat "$IX/index.js" 2>&1)"
cmp -s "$TPL/dashboard-index.html" "$IX/index.html" && cmp -s "$TPL/dashboard-lib.js" "$IX/dashboard-lib.js" && ok || bad "index.html or dashboard-lib.js not copied next to the boards"
[ ! -e "$IX/.index.lock" ] && [ -z "$(ls -A "$IX" | grep '^\.index\.js\.')" ] && ok || bad "a lock or a temporary file left: $(ls -A "$IX" | tr '\n' ' ')"
private "$IX/index.js" "$IX/index.html"
grep -qF "$(head -c 300 "$IX/one/data.js" | grep -o '"sig":"[0-9]*"')" "$IX/index.js" && ok || bad "the line of a board does not carry the sig of its data.js"

name="index: a quick build that changes nothing leaves index.js alone; a changed board rewrites only its line"
cp "$IX/index.js" "$T/ix.before"; touch -t 202001010000 "$IX/index.js"
ixrun "$Q" "$IX/two" --hook turn
[ -z "$(find "$IX/index.js" -newer "$T/ix.before")" ] && ok || bad "index.js rewritten by a tick with no change"
printf '| Status | Approved |\n' > "$Q/ai/changes/first/proposal.md"; rm -f "$IX/two/.hook-at"
ixrun "$Q" "$IX/two" --hook tool
[ "$(grep -c '"dir":"one"' "$IX/index.js")" = 1 ] && [ "$(ixline two q "$QP")" = 1 ] && ! cmp -s "$T/ix.before" "$IX/index.js" && ok || bad "index.js after a changed board: $(cat "$IX/index.js")"
grep -qF "$(head -c 300 "$IX/two/data.js" | grep -o '"sig":"[0-9]*"')" "$IX/index.js" && ok || bad "the new sig of the changed board is not in index.js"

name="index: the line of a board whose directory is gone is dropped by the next full build of another"
rm -rf "$IX/two"; ixrun "$P" "$IX/one"
[ "$(wc -l < "$IX/index.js" | tr -d ' ')" = 1 ] && [ "$(ixline one p "$PP")" = 1 ] && ok || bad "index.js: $(cat "$IX/index.js")"
rm -f "$IX/index.js"; ixrun "$P" "$IX/one"; [ "$(ixline one p "$PP")" = 1 ] && ok || bad "a removed index.js not written again"

name="index: none for a board inside the project (--out .board) — the script never writes to the project"
ixrun "$Q" "$Q/.board"; [ -f "$Q/.board/data.js" ] && [ ! -e "$Q/index.js" ] && [ ! -e "$Q/index.html" ] && [ ! -e "$Q/dashboard-lib.js" ] && ok || bad "written to the project: $(ls -A "$Q" | tr '\n' ' ')"
ixrun "$Q" "$Q/ai/board"; [ ! -e "$Q/ai/index.js" ] && ok || bad "index.js written to ai/ of the project"
rm -rf "$Q/.board" "$Q/ai/board"

name="index: the page loads only dashboard-lib.js, parses, declares no name of the lib, reads index.js and data.js"
srcs=$(grep -o '<script[^>]* src="[^"]*"' "$TPL/dashboard-index.html" | sed 's/.*src="//; s/"$//' | tr '\n' ' ')
[ "$srcs" = "dashboard-lib.js " ] && ok || bad "templates/dashboard-index.html loads \"$srcs\""
if command -v node >/dev/null 2>&1; then
  res=$(node -e '
    const fs = require("fs"), src = fs.readFileSync(process.argv[1], "utf8"), lib = require(process.argv[2]);
    const page = [...src.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]).join("\n");
    new Function(page);
    const twice = Object.keys(lib).filter(n => new RegExp("^(function|const|let) " + n + "\\b", "m").test(page));
    if (twice.length) throw new Error("defined in the page and in dashboard-lib.js: " + twice);
    for (const n of ["regentIndex", "regentBoard", "regentActive"]) if (!page.includes("window." + n + " = ")) throw new Error("no window." + n);
    for (const n of ["projectSummary", "esc", "fusd", "faviconHref"]) if (typeof lib[n] !== "function" || !page.includes(n + "(")) throw new Error("not called or not in the lib: " + n);
    if (!page.includes("\"index.js?t=\"") || !page.includes("\"/data.js?t=\"")) throw new Error("does not read index.js and data.js");
    console.log("ok")' "$TPL/dashboard-index.html" "$TPL/dashboard-lib.js" 2>&1)
  [ "$res" = ok ] && ok || bad "node: $res"
fi

# --- snapshot export: one self-contained HTML file ----------------------------------------------------------------
name="export: one HTML file with the page, data.js and every file inlined; nothing written to the board or the project"
mkdir -p "$T/tmp-ex"
listing() { (cd "$1" && find . -exec ls -ldT {} + 2>/dev/null || find . -exec ls -ld --time-style=full-iso {} +) | sort; }
before_o=$(listing "$O"); before_p=$(listing "$P")
out=$(cd "$P" && TMPDIR="$T/tmp-ex" REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O" --export "$T/snap.html" 2>&1); code=$?
expect_code 0; expect_has "^Snapshot: $T/snap.html\$"
[ "$(listing "$O")" = "$before_o" ] && ok || bad "the board directory changed: $(diff <(echo "$before_o") <(listing "$O") | head -5)"
[ "$(listing "$P")" = "$before_p" ] && ok || bad "the project changed: $(diff <(echo "$before_p") <(listing "$P") | head -5)"
[ -z "$(ls -A "$T/tmp-ex")" ] && ok || bad "temporary directory left: $(ls -A "$T/tmp-ex")"
! grep -q '<script[^>]* src=' "$T/snap.html" && [ "$(grep -c '^<script>$' "$T/snap.html")" = 5 ] && ok || bad "a script not inlined: $(grep -o '<script[^>]*>' "$T/snap.html" | sort | uniq -c | tr '\n' ' ')"
# the fixture's delta holds "</script>": inlined, it must not close the script it stands in (node below reads it back)
[ "$(grep -c '</script' "$T/snap.html")" = "$(grep -cE '^</script>$|<script>.*</script>$' "$T/snap.html")" ] && ok || bad "a </script> inside a script: $(grep -n '</script' "$T/snap.html" | grep -v ':</script>$' | head -3)"
private "$T/snap.html"
if command -v node >/dev/null 2>&1; then
  res=$(node -e '
    const fs = require("fs"), vm = require("vm"), src = fs.readFileSync(process.argv[1], "utf8");
    const scripts = [...src.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
    scripts.forEach(js => new Function(js));
    // the snapshot script: data.js and the files of the changes and specs, run as the page runs them
    const got = {}, w = { regentActive: (d, x) => { got["active/" + d] = x; }, regentArchive: (d, x) => { got["archive/" + d] = x; },
      regentSpec: (d, x) => { got["specs/" + d] = x; }, regentBoard: (d) => { got.board = d; }, location: { reload() { throw new Error("reload"); } } };
    w.window = w; vm.createContext(w);
    const snap = scripts.find(js => js.includes("window.regentSnapshot={}"));
    if (!snap) throw new Error("no snapshot script");
    vm.runInContext(snap, w);
    for (const f of Object.values(w.regentSnapshot)) f();
    const keys = Object.keys(w.regentSnapshot).sort().join(" ");
    if (keys !== "active/doing.js active/done-one.js active/draft-one.js archive/2026-01-02-old-change.js archive/2026-02-03-next.js data.js specs/auth.js") throw new Error("files: " + keys);
    if (!got.board || got.board.changes.length !== 3) throw new Error("data.js not run");
    const delta = got["active/doing"].files.find(f => f[0] === "specs/auth.md");
    if (!delta || !delta[1].includes("</script>")) throw new Error("the delta text did not survive the escaping: " + JSON.stringify(delta));
    // the page runs the inlined files instead of loading them, and does not poll
    const page = scripts[scripts.length - 1];
    if (!/const SNAP = window\.regentSnapshot/.test(page) || !page.includes("if (!SNAP) setInterval(load, POLL_MS)")) throw new Error("the page polls a snapshot");
    console.log("ok")' "$T/snap.html" 2>&1)
  [ "$res" = ok ] && ok || bad "node: $res"
fi
run --export "$T/x.html" --watch; expect_code 2
run --export "$T/x.html" --hook tool; expect_code 2
run --export; expect_code 2
run --out "$O" --export "$T/no-such-dir/x.html"; expect_code 2; expect_has '^ERROR cannot write'

# --- links: the editor of the file tabs and the address of a ticket ---------------------------------------------------
name="links: data.js names the project root, the editor and the ticket pattern; wrong values give the defaults"
O8="$T/out-links"
lrun() { out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$@" "$BASH" "$DASH" --out "$O8" 2>&1); code=$?; }
head8() { head -c 600 "$O8/data.js" | grep -o '"root":"[^"]*","editor":"[^"]*","tickets":"[^"]*"'; }
lrun env; [ "$(head8)" = "\"root\":\"$PP\",\"editor\":\"vscode\",\"tickets\":\"\"" ] && ok || bad "default: $(head8)"
lrun env REGENT_BOARD_EDITOR=phpstorm REGENT_BOARD_TICKET_URL='https://jira.example.com/browse/{id}'
[ "$(head8)" = "\"root\":\"$PP\",\"editor\":\"phpstorm\",\"tickets\":\"https://jira.example.com/browse/{id}\"" ] && ok || bad "set: $(head8)"
lrun env REGENT_BOARD_EDITOR=none; grep -qF '"editor":"none"' "$O8/data.js" && ok || bad "none: $(head8)"
for v in 'emacs' '"; alert(1); "'; do
  lrun env REGENT_BOARD_EDITOR="$v" REGENT_BOARD_TICKET_URL='javascript:alert({id})'
  grep -qF '"editor":"vscode","tickets":""' "$O8/data.js" && ok || bad "$v: $(head8)"
done
lrun env REGENT_BOARD_TICKET_URL='https://jira.example.com/browse/KEY'; grep -qF '"tickets":""' "$O8/data.js" && ok || bad "a pattern without {id} kept: $(head8)"
name="links: the project's .claude/regent.conf overrides the plugin option (Trello here, Jira elsewhere); the editor stays personal"
mkdir -p "$P/.claude"; printf 'board_ticket_url=https://trello.com/c/{id}\nboard_editor=idea\n' > "$P/.claude/regent.conf"
lrun env CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL='https://jira.example.com/browse/{id}' CLAUDE_PLUGIN_OPTION_BOARD_EDITOR=cursor
[ "$(head8)" = "\"root\":\"$PP\",\"editor\":\"cursor\",\"tickets\":\"https://trello.com/c/{id}\"" ] && ok || bad "project override: $(head8)"
rm -f "$P/.claude/regent.conf"
lrun env CLAUDE_PLUGIN_OPTION_BOARD_TICKET_URL='https://jira.example.com/browse/{id}'
[ "$(head8)" = "\"root\":\"$PP\",\"editor\":\"vscode\",\"tickets\":\"https://jira.example.com/browse/{id}\"" ] && ok || bad "plugin option only: $(head8)"
name="links: a snapshot carries no project root — no editor link leaves this machine; the ticket pattern stays"
out=$(cd "$P" && REGENT_BOARD_TICKET_URL='https://t.example/{id}' REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O8" --export "$T/snap-links.html" 2>&1)
grep -qF '"root":"","editor":"vscode","tickets":"https://t.example/{id}"' "$T/snap-links.html" && ! grep -qF "$PP" "$T/snap-links.html" && ok || bad "snapshot: $(grep -o '"root":"[^"]*"' "$T/snap-links.html")"

name="links: the address of a task commit from the origin remote — full builds read it, ticks reuse the cache"
curl8() { grep -o '"commiturl":"[^"]*"' "$O8/data.js"; }
lrun env; [ "$(curl8)" = '"commiturl":""' ] && ok || bad "no remote: $(curl8)"
g remote add origin git@gitlab.example.com:group/sub/shop.git
lrun env; [ "$(curl8)" = '"commiturl":"https://gitlab.example.com/group/sub/shop/-/commit/{sha}"' ] && ok || bad "ssh remote: $(curl8)"
[ "$(sed -n 2p "$O8/checks/commits")" = 'https://gitlab.example.com/group/sub/shop/-/commit/{sha}' ] && ok || bad "cache: $(cat "$O8/checks/commits")"
# a hook tick reads no remote: the cached answer stays until the next full build
g remote set-url origin https://oauth2:s3cr3t-token@github.com/owner/shop.git
cp "$O8/checks/commits" "$T/commits-full"
rm -f "$O8/.hook-at"; ( cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O8" --hook tool )
cmp -s "$O8/checks/commits" "$T/commits-full" && [ "$(curl8)" = '"commiturl":"https://gitlab.example.com/group/sub/shop/-/commit/{sha}"' ] && ok || bad "a tick read the remote again: $(curl8)"
lrun env; [ "$(curl8)" = '"commiturl":"https://github.com/owner/shop/commit/{sha}"' ] && ok || bad "github https with credentials: $(curl8)"
grep -rqF 's3cr3t' "$O8" && bad "the token reached the board: $(grep -rlF 's3cr3t' "$O8")" || ok
lrun env REGENT_BOARD_COMMIT_URL='https://code.example/c/{sha}'; [ "$(curl8)" = '"commiturl":"https://code.example/c/{sha}"' ] && ok || bad "override: $(curl8)"
lrun env REGENT_BOARD_COMMIT_URL=none; [ "$(curl8)" = '"commiturl":""' ] && [ ! -f "$O8/checks/commits" ] && ok || bad "none: $(curl8) $(ls "$O8/checks")"
for v in 'https://u:p@code.example/c/{sha}' 'javascript:alert({sha})' 'https://code.example/c/'; do
  lrun env REGENT_BOARD_COMMIT_URL="$v"; [ "$(curl8)" = '"commiturl":"https://github.com/owner/shop/commit/{sha}"' ] && ok || bad "refused $v: $(curl8)"
done
name="links: a snapshot keeps the commit address, never the credentials of the remote"
out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O8" --export "$T/snap-commits.html" 2>&1)
grep -qF '"commiturl":"https://github.com/owner/shop/commit/{sha}"' "$T/snap-commits.html" && ! grep -qF 's3cr3t' "$T/snap-commits.html" && ok || bad "snapshot: $(grep -o '"commiturl":"[^"]*"' "$T/snap-commits.html")"
g remote remove origin

# --- collectors: health (sdd-check.sh change) and drift, cached per change in checks/ ---------------------------
# A copy of the plugin whose sdd-check.sh notes every call and then runs the real one: what a build ran.
PL="$T/plug"; mkdir -p "$PL"
cp -R "$HERE/.." "$PL/scripts"; cp -R "$HERE/../../templates" "$PL/templates"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/calls"\nexec "$BASH" "%s/../sdd-check.sh" "$@"\n' "$T" "$HERE" > "$PL/scripts/sdd-check.sh"
O4="$T/out-checks"
crun() { : > "$T/calls"; out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$PL/scripts/dashboard.sh" --out "$O4" "$@" 2>&1); code=$?; }
calls() { grep -c -- "^$1" "$T/calls"; }
ran() { [ "$(calls 'change ')/$(calls 'drift ')" = "$1" ] && ok || bad "expected change/drift runs $1, got $(calls 'change ')/$(calls 'drift '): $(tr '\n' ';' < "$T/calls")"; }
health_of() { grep -o "\"dir\":\"$1\"[^{]*\"health\":\[[0-9]*,[0-9]*\]" "$O4/data.js" | sed 's/.*"health"://'; }
drift_of() { grep -o "\"dir\":\"$1\"[^{]*\"drift\":[0-9]*" "$O4/data.js" | sed 's/.*"drift"://'; }
g add -A; g commit -q -m "chore: the state the collector tests start from"

name="health: every active change checked on the first build — counts in data.js, lines in active/<dir>.js"
crun; expect_code 0
ran 3/1
[ "$(health_of draft-one)" = "[3,1]" ] && ok || bad "draft-one: health $(health_of draft-one), expected [3,1] (no design.md, no tasks.md, no delta; an empty delta)"
grep -qF '"health":"ERROR ai/changes/draft-one/design.md: missing file\nERROR ai/changes/draft-one/tasks.md: missing file\nERROR ai/changes/draft-one/specs/: no delta spec\nWARN  delta: no REQ and no INV — the delta is empty","preflight":"","overlap":[]});' "$O4/active/draft-one.js" && ok || bad "active/draft-one.js: no health lines: $(tail -c 300 "$O4/active/draft-one.js")"
data_not 'missing file'
[ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one), expected 1"
[ "$(ls "$O4/checks" | tr '\n' ' ')" = "branches commits doing.health done-one.drift done-one.health draft-one.health index overlap stale " ] && ok || bad "checks/: $(ls "$O4/checks" | tr '\n' ' ')"
private "$O4/checks" "$O4/checks/doing.health"
grep -q 'INFO' "$O4"/checks/*.health "$O4"/active/*.js && bad "INFO lines kept" || ok

name="collectors: nothing changed — no collector runs, on a full build and on a hook build"
before=$(cksum < "$O4/data.js")
crun; ran 0/0
[ "$(calls index)" = 0 ] && ok || bad "the requirements index ran with no main spec changed: $(tr '\n' ';' < "$T/calls")"
crun --hook turn; expect_code 0; ran 0/0
[ "$(calls 'drift-key ')/$(calls index)" = 0/0 ] && ok || bad "a scoped drift key or the index computed with nothing changed: $(tr '\n' ';' < "$T/calls")"
rm -f "$O4/.hook-at"; crun --hook tool; expect_code 0; ran 0/0
[ "$(calls 'drift-key ')/$(calls index)/$(calls overlap)" = 0/0/0 ] && ok || bad "a tool tick with nothing changed ran a collector: $(tr '\n' ';' < "$T/calls")"
[ "$before" = "$(cksum < "$O4/data.js")" ] && ok || bad "data.js rewritten"

name="health: a file of one change edited — only that change is checked again"
h1=$(health_of doing)
echo "- [ ] T-09: [BE] no way to check it — no REQ: x" >> "$C/doing/tasks.md"
crun; ran 1/0
[ "$(calls 'change doing')" = 1 ] && ok || bad "not doing: $(cat "$T/calls")"
w1=${h1#*,}; w1=${w1%]}
[ "$(health_of doing)" = "${h1%,*},$((w1 + 1))]" ] && ok || bad "doing: health $h1 → $(health_of doing), expected one more warning"
grep -qF 'T-09 without verification:' "$O4/active/doing.js" && ok || bad "active/doing.js: no line for T-09"
crun; ran 0/0

name="health: an untracked artifact of an approved change is an error until it is committed (TRACKED mode in the key)"
printf '# Design\n' > "$C/doing/design.md"
crun; ran 1/0
grep -qF 'ai/changes/doing/design.md: untracked in TRACKED mode' "$O4/active/doing.js" && ok || bad "no untracked error"
g add -A; g commit -q -m "docs: design of doing"
crun; [ "$(calls 'change doing')" = 1 ] && ok || bad "doing not checked again after the commit: $(cat "$T/calls")"
grep -qF 'untracked in TRACKED mode' "$O4/active/doing.js" && bad "untracked error kept after the commit" || ok

name="health: a main spec changed — every change is checked again (tasks refer to its REQ numbers), drift is not; the index once"
printf '\n### REQ-005: Logout\n\n- AC-1: the session ends\n' >> "$P/ai/specs/auth.md"
crun; ran 3/0
[ "$(calls index)" = 1 ] && ok || bad "the index did not run once after a main spec changed: $(tr '\n' ';' < "$T/calls")"
grep -qF 'auth: REQ-005 Logout (AC: 1)' "$O4/data.js" && ok || bad "data.js: the index lacks REQ-005"
grep -qF '### REQ-005: Logout' "$O4/specs/auth.js" && ok || bad "specs/auth.js: no REQ-005"
crun; ran 0/0; [ "$(calls index)" = 0 ] && ok || bad "the index ran again"

name="drift: a file of a verified change edited — its scoped key still stands, drift does not run"
printf '\nAnother note.\n' >> "$C/done-one/design.md"
crun; ran 1/0
[ "$(calls 'drift-key done-one')" = 1 ] && ok || bad "no scoped key for done-one: $(cat "$T/calls")"
[ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one)"

name="drift: a commit and an edit outside Affected Files — the scoped key stands, drift does not run"
g add -A; g commit -q -m "docs: notes"
crun; ran 0/0; [ "$(calls 'drift-key done-one')" = 1 ] && ok || bad "no scoped key after a commit"
echo 'x' > "$P/src/other.js"; g add src/other.js
crun; ran 0/0; [ "$(calls 'drift-key done-one')" = 1 ] && ok || bad "no scoped key after an edit elsewhere"
crun; ran 0/0; [ "$(calls 'drift-key done-one')" = 0 ] && ok || bad "the repo key was not kept after a scoped hit"

name="drift: an affected file back at its verified content, uncommitted — no drift; edited again — drift; committed — drift"
echo 'v1' > "$P/src/app.js"
crun; ran 0/1; [ "$(drift_of done-one)" = 0 ] && ok || bad "done-one: drift $(drift_of done-one), expected 0 (a stale drift)"
crun; ran 0/0; [ "$(drift_of done-one)" = 0 ] && ok || bad "done-one: drift $(drift_of done-one) from the cache"
echo 'v3' > "$P/src/app.js"
crun; ran 0/1; [ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one), expected 1 (a stale no-drift)"
echo 'v1' > "$P/src/app.js"; crun; [ "$(drift_of done-one)" = 0 ] && ok || bad "done-one: drift $(drift_of done-one), expected 0"
echo 'v4' > "$P/src/app.js"; g add -A; g commit -q -m "fix: again"
crun; ran 0/1; [ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one), expected 1 after the commit"

name="drift: an affected file removed and put back untracked — the cache follows the file on disk"
g rm -q src/app.js; g commit -q -m "chore: drop app.js"
crun; ran 0/1; [ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one), expected 1 (file removed)"
crun; ran 0/0
echo 'v1' > "$P/src/app.js"
crun; [ "$(drift_of done-one)" = 0 ] && ok || bad "done-one: drift $(drift_of done-one), expected 0 (untracked, verified content)"
echo 'v5' > "$P/src/app.js"
crun; [ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one), expected 1 (untracked, edited)"
g add -A; g commit -q -m "fix: app.js is back"
crun; [ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one), expected 1"
crun; ran 0/0

name="drift: the verdict is no longer PASS — no drift, no cache file; PASS again — drift runs"
sed 's/^Verdict: PASS/Verdict: FAIL/' "$C/done-one/verification.md" > "$T/v.md"; cp "$T/v.md" "$C/done-one/verification.md"
crun; ran 1/0; [ "$(drift_of done-one)" = 0 ] && [ ! -e "$O4/checks/done-one.drift" ] && ok || bad "drift $(drift_of done-one) or a cache file for a failed verification"
sed 's/^Verdict: FAIL/Verdict: PASS/' "$T/v.md" > "$C/done-one/verification.md"
crun; ran 1/1; [ "$(drift_of done-one)" = 1 ] && ok || bad "done-one: drift $(drift_of done-one), expected 1"

name="collectors: sdd-check.sh changed (a plugin update) — everything runs again"
echo '# a new version' >> "$PL/scripts/sdd-check.sh"
crun; ran 3/1
crun; ran 0/0

name="collectors: a damaged cache file — the collector runs again"
: > "$O4/checks/doing.health"; echo 'garbage' > "$O4/checks/done-one.drift"
before=$(cksum < "$O4/data.js")
crun; ran 1/1
[ "$before" = "$(cksum < "$O4/data.js")" ] && ok || bad "data.js differs after rebuilding the cache"

name="collectors: a board built with the cache equals a board built without one"
O5="$T/out-cold"
out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$PL/scripts/dashboard.sh" --out "$O5" 2>&1)
cmp -s "$O4/.body" "$O5/.body" && ok || bad "data.js body differs: $(diff "$O4/.body" "$O5/.body" | head -c 600)"
diff -r "$O4/active" "$O5/active" >/dev/null && ok || bad "active/ differs: $(diff -r "$O4/active" "$O5/active" | head -c 600)"

name="collectors: a change that disappeared — its cache files are removed"
mkdir -p "$C/gone-soon"; printf '| Status | Approved |\n' > "$C/gone-soon/proposal.md"
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse HEAD)" > "$C/gone-soon/verification.md"
crun; [ -f "$O4/checks/gone-soon.health" ] && [ -f "$O4/checks/gone-soon.drift" ] && ok || bad "no cache files for gone-soon: $(ls "$O4/checks" | tr '\n' ' ')"
rm -rf "$C/gone-soon"
crun; ran 0/0
[ "$(ls "$O4/checks" | tr '\n' ' ')" = "branches commits doing.health done-one.drift done-one.health draft-one.health index overlap stale " ] && ok || bad "checks/: $(ls "$O4/checks" | tr '\n' ' ')"

name="drift: the scoped keys of several verified changes are asked together, each once — the answers of a cold build"
for i in 1 2 3; do
  mkdir -p "$C/ver-$i" "$P/lib$i"; echo "v$i" > "$P/lib$i/a.js"
  printf '| Status | Approved |\n' > "$C/ver-$i/proposal.md"
  printf '# Design\n\n### Affected Files\n\n`lib%s/`\n' "$i" > "$C/ver-$i/design.md"
done
g add -A; g commit -q -m "feat: three libs"
vh=$(git -C "$P" rev-parse HEAD)
for i in 1 2 3; do printf 'Verdict: PASS\nCommit HEAD: %s\n' "$vh" > "$C/ver-$i/verification.md"; done
# a drift-key that waits (at most 5 s) for another one to start: only keys asked at the same time see each other
PL2="$T/plug2"; mkdir -p "$PL2"; cp -R "$HERE/.." "$PL2/scripts"; cp -R "$HERE/../../templates" "$PL2/templates"
cat > "$PL2/scripts/sdd-check.sh" <<EOF_WRAP
#!/usr/bin/env bash
echo "\$*" >> "$T/calls"
if [ "\$1" = drift-key ] && [ \$# -eq 2 ]; then
  i=0; while [ \$i -lt 50 ] && [ "\$(grep -c '^drift-key ver-' "$T/calls")" -lt 2 ]; do sleep 0.1; i=\$((i + 1)); done
  [ \$i -lt 50 ] && echo "together \$2" >> "$T/calls"
fi
exec "\$BASH" "$HERE/../sdd-check.sh" "\$@"
EOF_WRAP
O6="$T/out-keys"
krun() { : > "$T/calls"; out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$PL2/scripts/dashboard.sh" --out "$O6" 2>&1); code=$?; }
kdrift() { grep -o "\"dir\":\"$1\"[^{]*\"drift\":[0-9]*" "$O6/data.js" | sed 's/.*"drift"://'; }
krun; expect_code 0
[ "$(kdrift ver-1)/$(kdrift ver-2)/$(kdrift ver-3)" = 0/0/0 ] && ok || bad "drift $(kdrift ver-1)/$(kdrift ver-2)/$(kdrift ver-3), expected 0/0/0"
echo 'w2' > "$P/lib2/a.js"; echo 'x' >> "$P/src/other.js"
krun; expect_code 0
[ "$(calls 'together ver-1')/$(calls 'together ver-3')" = 1/1 ] && ok || bad "the keys of ver-1 and ver-3 were not asked at the same time: $(tr '\n' ';' < "$T/calls")"
[ "$(calls 'drift-key ver-1')/$(calls 'drift-key ver-3')/$(calls 'drift ver-')" = 1/1/1 ] && ok || bad "expected one key for ver-1 and ver-3, one drift run: $(tr '\n' ';' < "$T/calls")"
[ "$(calls 'drift ver-2')" = 1 ] && [ "$(calls 'drift-key ver-2')" = 2 ] && ok || bad "ver-2: expected a drift run between two keys: $(tr '\n' ';' < "$T/calls")"
[ "$(kdrift ver-1)/$(kdrift ver-2)/$(kdrift ver-3)" = 0/1/0 ] && ok || bad "drift $(kdrift ver-1)/$(kdrift ver-2)/$(kdrift ver-3), expected 0/1/0"
ls "$O6/checks" | grep -q '\.key' && bad "a key file left in checks/: $(ls "$O6/checks" | tr '\n' ' ')" || ok
rm -rf "$O5"; out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$PL/scripts/dashboard.sh" --out "$O5" 2>&1)
cmp -s "$O6/.body" "$O5/.body" && ok || bad "data.js body differs from a cold build: $(diff "$O6/.body" "$O5/.body" | head -c 600)"
echo 'stale' > "$O6/checks/ver-1.key"
krun; [ "$(calls 'drift ')" = 0 ] && [ ! -e "$O6/checks/ver-1.key" ] && [ "$(kdrift ver-1)" = 0 ] && ok || bad "a key file of a killed build was kept or read: $(tr '\n' ';' < "$T/calls")"
git -C "$P" checkout -q -- lib2/a.js src/other.js; rm -rf "$C/ver-1" "$C/ver-2" "$C/ver-3"; crun

# --- overlap: `sdd-check.sh overlap`, one run for all active changes, cached in checks/overlap ---------------
overlap_of() { grep -o "\"dir\":\"$1\"[^{]*\"overlap\":\[[^{]*\],\"type\"" "$O4/data.js" | sed 's/.*"overlap"://; s/,"type"$//'; }
# the lists of active/<dir>.js: the items the panel shows (the summary holds only the counts)
overlap_list() { sed -n 's/.*,"overlap":\(.*\)});$/\1/p' "$O4/active/$1.js"; }
name="overlap: two active changes that share a path or a REQ name each other in their summaries"
crun; [ "$(calls overlap)" = 0 ] && ok || bad "overlap ran with nothing changed: $(tr '\n' ';' < "$T/calls")"
[ "$(overlap_of done-one)" = "[]" ] && ok || bad "done-one: overlap $(overlap_of done-one), expected none"
mkdir -p "$C/twin/specs"; printf '| Status | Draft |\n' > "$C/twin/proposal.md"
printf '# Design\n\n### Affected Files\n\n`src/`, `a.js`, `b.js`, `c.js`, `d.js`, `e.js`, `f.js`\n' > "$C/twin/design.md"
printf '# Design\n\n## Affected Files\n\n- `src/app.js`, `a.js`, `b.js`, `c.js`, `d.js`, `e.js`, `f.js`\n' > "$C/done-one/design.md"
printf '# Delta\n\n## MODIFIED\n\n### REQ-002: Lockout "quoted"\n\n- AC-1: x\n' > "$C/twin/specs/pay.md"
printf '# Delta\n\n## ADDED\n\n### REQ-002: Lockout\n\n- AC-1: x\n' > "$C/doing/specs/pay.md"
crun; expect_code 0
[ "$(calls overlap)" = 1 ] && ok || bad "overlap did not run once after a design.md changed: $(tr '\n' ';' < "$T/calls")"
[ "$(overlap_of done-one)" = '[["twin",7]]' ] && ok || bad "done-one: overlap $(overlap_of done-one)"
[ "$(overlap_of twin)" = '[["doing",1],["done-one",7]]' ] && ok || bad "twin: overlap $(overlap_of twin)"
[ "$(overlap_of doing)" = '[["twin",1]]' ] && ok || bad "doing: overlap $(overlap_of doing)"
[ "$(overlap_of draft-one)" = "[]" ] && ok || bad "draft-one: overlap $(overlap_of draft-one)"
[ "$(overlap_list done-one)" = '[["twin",["src/app.js","a.js","b.js","c.js","d.js","e.js"],7]]' ] && ok || bad "active/done-one.js: overlap $(overlap_list done-one)"
[ "$(overlap_list twin)" = '[["doing",["REQ-002"],1],["done-one",["src/app.js","a.js","b.js","c.js","d.js","e.js"],7]]' ] && ok || bad "active/twin.js: overlap $(overlap_list twin)"
[ "$(overlap_list draft-one)" = "[]" ] && ok || bad "active/draft-one.js: overlap $(overlap_list draft-one)"
grep -q 'src/app.js' "$O4/data.js" && bad "data.js holds the shared items" || ok
private "$O4/checks/overlap"

name="overlap: cached — it runs again only when a design.md or a delta changed, on a hook build too"
crun; [ "$(calls overlap)" = 0 ] && ok || bad "overlap ran with nothing changed"
echo "- [ ] T-10: [BE] another — no REQ: x — verification: y" >> "$C/doing/tasks.md"; printf '\nNote.\n' >> "$C/twin/proposal.md"
crun --hook turn; [ "$(calls overlap)" = 0 ] && ok || bad "overlap ran after an edit of tasks.md and proposal.md: $(tr '\n' ';' < "$T/calls")"
printf '# Delta\n\n## MODIFIED\n\n### REQ-077: Other\n\n- AC-1: x\n' > "$C/twin/specs/pay.md"
crun --hook turn; [ "$(calls overlap)" = 1 ] && ok || bad "overlap did not run after a delta changed: $(tr '\n' ';' < "$T/calls")"
[ "$(overlap_of doing)" = "[]" ] && ok || bad "doing: overlap $(overlap_of doing), expected none"
: > "$O4/checks/overlap"; crun; [ "$(calls overlap)" = 1 ] && ok || bad "a damaged cache file did not run overlap again"
rm -rf "$O5"; out=$(cd "$P" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$PL/scripts/dashboard.sh" --out "$O5" 2>&1)
cmp -s "$O4/.body" "$O5/.body" && ok || bad "data.js body differs from a cold build: $(diff "$O4/.body" "$O5/.body" | head -c 600)"
name="overlap: REGENT_BOARD_OVERLAP=0 — no sdd-check.sh overlap, no overlap on the cards, the cache removed"
REGENT_BOARD_OVERLAP=0 crun --hook turn
[ "$(calls overlap)" = 0 ] && [ ! -e "$O4/checks/overlap" ] && [ "$(overlap_of done-one)/$(overlap_of twin)" = "[]/[]" ] && [ "$(overlap_list twin)" = "[]" ] \
  && ok || bad "with the switch off: $(calls overlap) runs, $(ls "$O4/checks" | tr '\n' ' '), done-one $(overlap_of done-one)"
crun; [ "$(calls overlap)" = 1 ] && [ "$(overlap_of done-one)" = '[["twin",7]]' ] && ok || bad "switched on again: $(calls overlap) runs, done-one $(overlap_of done-one)"
rm -rf "$C/twin"; rm -f "$C/doing/specs/pay.md"; crun
[ "$(calls overlap)" = 1 ] && [ "$(overlap_of done-one)" = "[]" ] && ok || bad "done-one: overlap $(overlap_of done-one) after twin is gone"

# --- preflight: `sdd-check.sh preflight` of the changes in Propose / Approved, full builds only, cached per change ---
preflight_of() { grep -o "\"dir\":\"$1\"[^{]*\"preflight\":\[[0-9]*,[0-9]*\]" "$O4/data.js" | sed 's/.*"preflight"://'; }
name="preflight: a change in Propose with a delta is checked on a full build — counts in data.js, lines in active/<dir>.js"
mkdir -p "$C/pf-one/specs"; printf '| Status | Draft |\n' > "$C/pf-one/proposal.md"
printf '# Delta\n\n## ADDED\n\n### REQ-001: Login again\n\n- AC-1: x\n' > "$C/pf-one/specs/auth.md"
crun; expect_code 0
[ "$(calls 'preflight ')" = 1 ] && [ "$(calls 'preflight pf-one')" = 1 ] && ok || bad "expected one preflight, of pf-one (draft-one has no delta, doing and done-one are past Approved): $(tr '\n' ';' < "$T/calls")"
[ "$(preflight_of pf-one)" = "[1,0]" ] && ok || bad "pf-one: preflight $(preflight_of pf-one), expected [1,0]"
[ "$(preflight_of doing)/$(preflight_of draft-one)" = "[0,0]/[0,0]" ] && ok || bad "doing, draft-one: preflight $(preflight_of doing)/$(preflight_of draft-one)"
grep -qF '"preflight":"ERROR ai/changes/pf-one/specs/auth.md:5 REQ-001 (ADDED) already exists in ai/specs/auth.md' "$O4/active/pf-one.js" && ok || bad "active/pf-one.js: no preflight line: $(tail -c 300 "$O4/active/pf-one.js")"
[ -f "$O4/checks/pf-one.preflight" ] && [ ! -e "$O4/checks/doing.preflight" ] && ok || bad "checks/: $(ls "$O4/checks" | tr '\n' ' ')"
private "$O4/checks/pf-one.preflight"
grep -q 'INFO' "$O4/checks/pf-one.preflight" && bad "INFO lines kept" || ok

name="preflight: nothing changed — the cached answer; a hook tick (turn, tool) never runs it"
crun; [ "$(calls 'preflight ')" = 0 ] && ok || bad "preflight ran with nothing changed: $(tr '\n' ';' < "$T/calls")"
g commit -q --allow-empty -m "chore: move the branch tip"
crun --hook turn; expect_code 0
[ "$(calls 'preflight ')" = 0 ] && [ "$(preflight_of pf-one)" = "[1,0]" ] && ok || bad "turn tick: preflight ran or its answer is gone: $(preflight_of pf-one); $(tr '\n' ';' < "$T/calls")"
rm -f "$O4/.hook-at"; crun --hook tool; expect_code 0
[ "$(calls 'preflight ')" = 0 ] && [ "$(preflight_of pf-one)" = "[1,0]" ] && ok || bad "tool tick: preflight ran or its answer is gone: $(preflight_of pf-one); $(tr '\n' ';' < "$T/calls")"

name="preflight: the next full build sees the moved branch tip"
crun; [ "$(calls 'preflight pf-one')" = 1 ] && ok || bad "no preflight after the branch tip moved: $(tr '\n' ';' < "$T/calls")"
crun; [ "$(calls 'preflight ')" = 0 ] && ok || bad "preflight ran again"

name="preflight: a delta edited — a tick shows no answer (it may be stale), the next full build runs it again"
printf '# Delta\n\n## ADDED\n\n### REQ-007: Login again\n\n- AC-1: x\n' > "$C/pf-one/specs/auth.md"
crun --hook turn; [ "$(calls 'preflight ')" = 0 ] && [ "$(preflight_of pf-one)" = "[0,0]" ] && [ ! -e "$O4/checks/pf-one.preflight" ] && ok || bad "turn tick after a delta edit: $(preflight_of pf-one); $(ls "$O4/checks" | tr '\n' ' '); $(tr '\n' ';' < "$T/calls")"
crun; [ "$(calls 'preflight pf-one')" = 1 ] && [ "$(preflight_of pf-one)" = "[0,0]" ] && [ -f "$O4/checks/pf-one.preflight" ] && ok || bad "full build after a delta edit: $(preflight_of pf-one); $(tr '\n' ';' < "$T/calls")"

name="preflight: a change past Approved (a task checked off) or Rejected is not checked, its answer removed"
printf '| Status | Approved |\n' > "$C/pf-one/proposal.md"; printf -- '- [x] T-01: [BE] x — REQ-007/AC-1 — verification: y\n' > "$C/pf-one/tasks.md"
crun; [ "$(calls 'preflight ')" = 0 ] && [ ! -e "$O4/checks/pf-one.preflight" ] && ok || bad "an applied change checked: $(ls "$O4/checks" | tr '\n' ' '); $(tr '\n' ';' < "$T/calls")"
printf -- '- [ ] T-01: [BE] x — REQ-007/AC-1 — verification: y\n' > "$C/pf-one/tasks.md"
crun; [ "$(calls 'preflight pf-one')" = 1 ] && ok || bad "an Approved change with no task done not checked: $(tr '\n' ';' < "$T/calls")"
printf '| Status | Rejected |\n' > "$C/pf-one/proposal.md"
crun; [ "$(calls 'preflight ')" = 0 ] && [ ! -e "$O4/checks/pf-one.preflight" ] && ok || bad "a rejected change checked: $(tr '\n' ';' < "$T/calls")"
rm -rf "$C/pf-one"; crun
[ "$(ls "$O4/checks" | grep -c preflight)" = 0 ] && ok || bad "checks/: $(ls "$O4/checks" | tr '\n' ' ')"

# --- stale archive: `sdd-check.sh stale`, one run for the whole archive, full builds only, cached in checks/stale ---
stale_field() { grep -o '"stale":{[^}]*}' "$O4/data.js"; }
name="stale: an archived change whose Affected Files a commit changed outside the cycle — its lines in data.js"
crun; [ "$(calls stale)" = 0 ] && ok || bad "stale ran with nothing changed: $(tr '\n' ';' < "$T/calls")"
printf '# Design\n\n## Affected Files\n\n- `src/old.js`\n' > "$A/design.md"; echo 'v1' > "$P/src/old.js"
g add "$A/design.md" src/old.js; g commit -q -m "chore: archive old-change"
echo 'v2' > "$P/src/old.js"; g add src/old.js; g commit -q -m "fix: patch \"old\" by hand"
crun; expect_code 0
[ "$(calls stale)" = 1 ] && ok || bad "stale did not run after a commit: $(tr '\n' ';' < "$T/calls")"
stale_field | grep -qE '^"stale":\{"2026-01-02-old-change":\["[0-9a-f]{8} [0-9-]{10} fix: patch \\"old\\" by hand"' && ok || bad "data.js: $(stale_field)"
grep -q 'change files touched outside' "$O4/data.js" && bad "the tail of the stale line kept" || ok
private "$O4/checks/stale"

name="stale: nothing changed — the cached answer; a hook tick (turn, tool) never runs it, it keeps the last answer"
crun; [ "$(calls stale)" = 0 ] && ok || bad "stale ran with nothing changed: $(tr '\n' ';' < "$T/calls")"
before=$(stale_field)
echo 'v3' > "$P/src/old.js"; g add src/old.js; g commit -q -m "fix: another patch"
crun --hook turn; expect_code 0
[ "$(calls stale)" = 0 ] && [ "$(stale_field)" = "$before" ] && ok || bad "turn tick: $(stale_field); $(tr '\n' ';' < "$T/calls")"
rm -f "$O4/.hook-at"; crun --hook tool; expect_code 0
[ "$(calls stale)" = 0 ] && [ "$(stale_field)" = "$before" ] && ok || bad "tool tick: $(stale_field); $(tr '\n' ';' < "$T/calls")"

name="stale: the next full build sees the new commit; a ticket key in the subject is a cycle commit"
crun; [ "$(calls stale)" = 1 ] && stale_field | grep -qF 'fix: another patch' && ok || bad "full build: $(stale_field); $(tr '\n' ';' < "$T/calls")"
echo 'v4' > "$P/src/old.js"; g add src/old.js; g commit -q -m "fix: KEY-7 follow-up"
crun; [ "$(calls stale)" = 1 ] && ! stale_field | grep -qF 'KEY-7' && ok || bad "a ticketed commit counted: $(stale_field)"

name="stale: a cache written before sdd-check.sh named the archive directory (lines by name) still reaches data.js"
{ sed -n 1p "$O4/checks/stale"; sed -n '2,$p' "$O4/checks/stale" | sed 's/^WARN  2026-01-02-old-change: /WARN  old-change: /'; } > "$T/stale-old"
mv -f "$T/stale-old" "$O4/checks/stale"; crun --hook turn
stale_field | grep -qE '^"stale":\{"old-change":\["[0-9a-f]{8}' && ok || bad "old cache: $(stale_field)"

name="stale: a tick with no answer yet shows none"
rm -rf "$O4/checks/stale"; crun --hook turn
[ "$(calls stale)" = 0 ] && [ "$(stale_field)" = '"stale":{}' ] && ok || bad "first tick: $(stale_field)"
crun

# --- changes on other branches: local branches (git grep over their tips) and worktrees (their files), full builds only
# A git on PATH that notes every call: what a build asked git.
GB="$T/gitbin"; mkdir -p "$GB"; REALGIT=$(command -v git)
printf '#!/usr/bin/env bash\necho "$*" >> "%s/gitcalls"\nexec "%s" "$@"\n' "$T" "$REALGIT" > "$GB/git"; chmod +x "$GB/git"
P3="$T/p3"; O7="$T/out-branches"
g3() { git -C "$P3" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
brun() { : > "$T/gitcalls"; out=$(cd "$P3" && PATH="$GB:$PATH" REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O7" "$@" 2>&1); code=$?; }
ghosts() { grep -o '"ghosts":\[.*\],"changes":' "$O7/data.js" | sed 's/^"ghosts"://; s/,"changes":$//' | sed "s|$(cd "$T" && pwd -P)/|T/|g; s|$T/|T/|g"; }
gitcalls() { grep -cE -- "$1" "$T/gitcalls"; }
mkdir -p "$P3/ai/docs" "$P3/ai/changes/here-one"
printf '| Status | Draft |\n' > "$P3/ai/changes/here-one/proposal.md"; : > "$P3/ai/docs/x.md"
g3 init -q -b master; g3 add ai/docs/x.md ai/changes/here-one/proposal.md; g3 commit -q -m "feat: start"
g3 checkout -q -b feat/x; mkdir -p "$P3/ai/changes/br-one"
printf '# Proposal\n\n| Status | Approved |\n' > "$P3/ai/changes/br-one/proposal.md"
printf -- '- [x] T-01: [BE] a\n- [ ] T-02: [BE] b\n```\n- [x] T-99: inside a code block\n```\n' > "$P3/ai/changes/br-one/tasks.md"
g3 add ai/changes/br-one/proposal.md ai/changes/br-one/tasks.md; g3 commit -q -m "feat: br-one"
g3 checkout -q master; g3 branch wt-branch; g3 branch only-here; g3 worktree add -q "$T/p3-wt" wt-branch
mkdir -p "$T/p3-wt/ai/changes/wt-one"; printf 'Status: Draft\r\n' > "$T/p3-wt/ai/changes/wt-one/proposal.md"

name="branches: the changes of other local branches and worktrees — status and tasks, the worktree's files on disk"
brun; expect_code 0
[ "$(ghosts)" = '[["wt-branch","here-one","Draft",0,0,"T/p3-wt"],["wt-branch","wt-one","Draft",0,0,"T/p3-wt"],["feat/x","br-one","Approved",1,2,""],["feat/x","here-one","Draft",0,0,""],["only-here","here-one","Draft",0,0,""]]' ] && ok || bad "ghosts: $(ghosts)"
[ "$(gitcalls '^grep ')" = 1 ] && grep -q '^grep .* refs/heads/feat/x refs/heads/only-here -- ' "$T/gitcalls" && ok || bad "expected one git grep over feat/x and only-here (not master, not wt-branch): $(grep '^grep' "$T/gitcalls")"
grep -q 'refs/remotes' "$T/gitcalls" && bad "remote branches read" || ok
[ -f "$O7/checks/branches" ] && ok || bad "no checks/branches"
private "$O7/checks/branches"

name="branches: nothing moved — the cached answer, no git grep"
brun; [ "$(gitcalls '^grep ')/$(gitcalls '^for-each-ref ')" = 0/1 ] && ok || bad "expected no git grep and one for-each-ref: $(tr '\n' ';' < "$T/gitcalls")"

name="branches: a hook tick (turn, tool) never runs the collector — it keeps the last answer though a branch moved"
g3 checkout -q feat/x; mkdir -p "$P3/ai/changes/br-two"; printf '| Status | Draft |\n' > "$P3/ai/changes/br-two/proposal.md"
g3 add ai/changes/br-two/proposal.md; g3 commit -q -m "feat: br-two"; g3 checkout -q master
printf '\n- [x] T-01: done\n' > "$T/p3-wt/ai/changes/wt-one/tasks.md"
before=$(ghosts)
brun --hook turn; expect_code 0
[ "$(gitcalls '^(grep|for-each-ref|worktree) ')" = 0 ] && ok || bad "a turn tick asked git for branches: $(tr '\n' ';' < "$T/gitcalls")"
[ "$(ghosts)" = "$before" ] && ok || bad "turn tick: ghosts $(ghosts)"
rm -f "$O7/.hook-at"; brun --hook tool; expect_code 0
[ "$(gitcalls '^(grep|for-each-ref|worktree) ')" = 0 ] && ok || bad "a tool tick asked git for branches: $(tr '\n' ';' < "$T/gitcalls")"
[ "$(ghosts)" = "$before" ] && ok || bad "tool tick: ghosts $(ghosts)"

name="branches: the next full build (by hand, the start hook) sees the new tip and the worktree's new file"
brun; expect_code 0; [ "$(gitcalls '^grep ')" = 1 ] && ok || bad "no git grep after a branch moved"
ghosts | grep -qF '["feat/x","br-two","Draft",0,0,""]' && ghosts | grep -qF '["wt-branch","wt-one","Draft",1,1,"T/p3-wt"]' && ok || bad "ghosts: $(ghosts)"
printf '\n- [ ] T-02: open\n' >> "$T/p3-wt/ai/changes/wt-one/tasks.md"
: > "$T/gitcalls"; out=$(cd "$P3" && PATH="$GB:$PATH" REGENT_BOARDS="$T/boards3" REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --hook start 2>&1)
grep -qF '["wt-branch","wt-one","Draft",1,2,' "$(ls -d "$T"/boards3/*/ | head -n 1)data.js" && ok || bad "start hook: the worktree's edit not seen: $(grep -o '"ghosts":[^{]*' "$T"/boards3/*/data.js)"

name="branches: a tick with no answer yet shows none"
rm -rf "$O7"; brun --hook turn; expect_code 0
[ "$(ghosts)" = "[]" ] && [ "$(gitcalls '^grep ')" = 0 ] && ok || bad "first turn tick: ghosts $(ghosts)"

name="branches: off with REGENT_BOARD_BRANCHES=0 — no ghosts, no git grep, the cache file removed"
brun; [ -f "$O7/checks/branches" ] || bad "no cache to remove"
: > "$T/gitcalls"; out=$(cd "$P3" && PATH="$GB:$PATH" REGENT_BOARD_BRANCHES=0 REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$O7" 2>&1)
[ "$(ghosts)" = "[]" ] && [ "$(gitcalls '^(grep|for-each-ref) ')" = 0 ] && [ ! -e "$O7/checks/branches" ] && ok || bad "off: ghosts $(ghosts), calls $(tr '\n' ';' < "$T/gitcalls")"
git -C "$P3" worktree remove --force "$T/p3-wt" >/dev/null 2>&1

name="collectors: no git — health only, the board builds"
NG="$T/nogit"; mkdir -p "$NG/ai/changes/solo" "$NG/ai/docs"
printf '| Status | Approved |\n' > "$NG/ai/changes/solo/proposal.md"; printf 'Verdict: PASS\nCommit HEAD: abc1234\n' > "$NG/ai/changes/solo/verification.md"
out=$(cd "$NG" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$T/out-nogit" 2>&1); code=$?
expect_code 0
grep -qF '"drift":0,"health":[3,1],' "$T/out-nogit/data.js" && ok || bad "nogit: $(grep -o '"name":"solo"[^}]*' "$T/out-nogit/data.js")"

# --- SDD directory: dir in .claude/regent.conf -----------------------------------------------------------------------------
name="dir: dir=docs/sdd — the board reads docs/sdd/ (not ai/ next to it), names it in data.js, finds other branches"
DP="$T/dirp"; S="$DP/docs/sdd"
mkdir -p "$S/docs" "$S/specs" "$S/changes/solo" "$S/changes/archive/2026-01-02-gone" "$DP/ai/docs" "$DP/ai/changes/stray"
mkdir -p "$DP/.claude"; printf '# Regent project settings\ndir=docs/sdd\n' > "$DP/.claude/regent.conf"
printf '# Spec: pay\n\n### REQ-001: Pay\n\n- AC-1: x\n' > "$S/specs/pay.md"
printf '| Status | Approved |\n' > "$S/changes/solo/proposal.md"
printf -- '- [x] T-01: a\n- [ ] T-02: b\n' > "$S/changes/solo/tasks.md"
printf '| Status | Approved |\n' > "$S/changes/archive/2026-01-02-gone/proposal.md"
printf '| Status | Draft |\n' > "$DP/ai/changes/stray/proposal.md"
gd() { git -C "$DP" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
gd -c init.defaultBranch=main init -q; gd add -A; gd commit -m init
gd checkout -q -b feat/side; mkdir -p "$S/changes/side"; printf '| Status | Draft |\n' > "$S/changes/side/proposal.md"
gd add -A; gd commit -m side; gd checkout -q main
out=$(cd "$DP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$T/out-dir" 2>&1); code=$?
expect_code 0
for v in '"idle":7,"sdd":"docs/sdd",' '"name":"solo","dir":"solo","place":"active"' 'pay: REQ-001 Pay (AC: 1)' '["feat/side","side","Draft",0,0,""]'; do
  grep -qF -- "$v" "$T/out-dir/data.js" && ok || bad "missing from data.js: $v"
done
grep -qF '"stray"' "$T/out-dir/data.js" && bad "ai/changes/ next to docs/sdd/ was read" || ok
ls "$T/out-dir/archive/" 2>/dev/null | grep -q gone && ok || bad "archive/: no file of the archived change"
name="dir: the default project carries sdd ai"
grep -qF '"idle":7,"sdd":"ai",' "$O/data.js" && ok || bad "data.js: no \"sdd\":\"ai\""
name="dir: dir=docs/sdd without docs/sdd/ — exit 2 naming it; a hook build stays silent"
mkdir -p "$DP/.claude"; printf 'dir=docs/none\n' > "$DP/.claude/regent.conf"
out=$(cd "$DP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$T/out-dir2" 2>&1); code=$?
expect_code 2; expect_has '^ERROR no docs/none/ directory'
out=$(cd "$DP" && REGENT_BOARDS="$T/boards-dir" REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --hook turn 2>&1); code=$?
expect_code 0; [ -e "$T/boards-dir" ] && bad "a hook build ran without docs/none/docs" || ok

# --- usage of the autopilot worktrees: a run in <AP>/<project>-<cksum>/wt/ directory shows in the change's usage ---
name="usage: a run in an autopilot worktree transcript directory is in data.js (no REGENT_TRANSCRIPTS)"
UP="$T/ap-proj"; UCC="$T/ap-cc"; UAP="$T/ap-home"
mkdir -p "$UP/ai/changes/a1" "$UCC/projects"
printf '| Status | Approved |\n' > "$UP/ai/changes/a1/proposal.md"
UD="$UCC/projects/$(printf '%s' "$UAP/ap-proj-$(printf '%s\n' "$UP" | cksum | cut -d' ' -f1)/wt/7-feat" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$UD"
{
  printf '{"promptId":"p1","type":"user","message":{"role":"user","content":"<command-name>/regent:apply</command-name>\\n<command-args>a1</command-args>"},"timestamp":"2026-11-20T11:00:00.000Z"}\n'
  printf '{"parentUuid":"x","message":{"model":"claude-opus-5-5","id":"msg_u1","type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}},"type":"assistant","timestamp":"2026-11-20T11:01:00.000Z","effort":"high"}\n'
} > "$UD/u1.jsonl"
out=$(cd "$UP" && CLAUDE_CONFIG_DIR="$UCC" REGENT_AUTOPILOT_HOME="$UAP" "$BASH" "$DASH" --out "$T/out-ap" 2>&1); code=$?
expect_code 0
grep -qF "$(printf 'R\tu1:p1\ta1\t/regent:apply\t')" "$T/out-ap/data.js" && ok || bad "data.js: no run u1:p1 of a1"

# --- two plugin versions, one board: .writer, the guard, --force, the "older" banner ---------------------------------
EV="$T/ev"; EP="$T/ev-proj"; NEWER="$T/newer-root"; MYVER=$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$HERE/../../.claude-plugin/plugin.json" | head -n 1)
MYROOT=$(cd "$HERE/../.." && pwd)
mkdir -p "$EP/ai/changes/w1" "$EP/ai/docs" "$NEWER/.claude-plugin" "$EV"
printf '| Status | Draft |\n' > "$EP/ai/changes/w1/proposal.md"
printf '{"name":"regent","version":"99.0.0"}\n' > "$NEWER/.claude-plugin/plugin.json"
evrun() { out=$(cd "$EP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$EV/b" "$@" 2>&1); code=$?; }
evhook() { out=$(cd "$EP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$EV/b" --hook turn 2>&1); code=$?; rm -f "$EV/b/.hook-at"; }
evsum() { cksum < "$EV/b/data.js"; }

name="writer: a build records its version and root in .writer and in data.js"
evrun; expect_code 0
[ "$(cat "$EV/b/.writer" 2>/dev/null)" = "$(printf '%s\t%s' "$MYVER" "$MYROOT")" ] && ok || bad ".writer: $(cat "$EV/b/.writer" 2>&1)"
head -c 300 "$EV/b/data.js" | grep -qF "\"writer\":\"$MYVER\"" && ok || bad "data.js has no writer"
grep -qF '"older"' "$EV/b/data.js" && bad "older on a first build" || ok

name="writer: a hook build of a lower version, the board recorded by a newer root that exists, does nothing and says nothing"
printf '%s\t%s\n' 99.0.0 "$NEWER" > "$EV/b/.writer"
printf '| Status | Approved |\n' > "$EP/ai/changes/w1/proposal.md"
s1=$(evsum); evhook; expect_code 0
[ -z "$out" ] && ok || bad "hook printed output"
[ "$(evsum)" = "$s1" ] && ok || bad "data.js changed under a newer writer"
[ "$(cut -f1 "$EV/b/.writer")" = 99.0.0 ] && ok || bad ".writer overwritten"

name="writer: a .writer nobody has touched for over an hour (a newer root no longer in use) lets this version take the board over"
printf '%s\t%s\n' 99.0.0 "$NEWER" > "$EV/b/.writer"; touch -t 202001010000 "$EV/b/.writer"
evhook; expect_code 0
[ "$(cut -f1 "$EV/b/.writer")" = "$MYVER" ] && ok || bad "a stale .writer still blocks: $(cat "$EV/b/.writer")"
name="writer: a build of the same version refreshes the time of .writer"
touch -t 202001010000 "$EV/b/.writer"
evhook; expect_code 0
[ -z "$(find "$EV/b/.writer" -mmin +60)" ] && ok || bad ".writer not touched by a build"
printf '%s\t%s\n' 99.0.0 "$NEWER" > "$EV/b/.writer"
s1=$(evsum)
printf '| Status | Draft |\n' > "$EP/ai/changes/w1/proposal.md"   # a forced build must differ from s1

name="writer: a build by hand over a newer writer prints an INFO line and the board path, writes nothing"
evrun; expect_code 0
expect_has "^INFO the board was written by Regent 99.0.0 \($NEWER\), newer than this one \($MYVER\)"
expect_has "^Board: "
[ "$(evsum)" = "$s1" ] && ok || bad "data.js changed by a build by hand"

name="writer: --force builds anyway and takes the board over"
evrun --force; expect_code 0
[ "$(evsum)" != "$s1" ] && ok || bad "data.js not rebuilt with --force"
printf '| Status | Approved |\n' > "$EP/ai/changes/w1/proposal.md"; evhook
[ "$(cut -f1 "$EV/b/.writer")" = "$MYVER" ] && ok || bad ".writer not taken over"

name="writer: a recorded root that is gone, the same root, or an older one never blocks"
printf '%s\t%s\n' 99.0.0 "$T/gone-root" > "$EV/b/.writer"
printf '| Status | Draft |\n' > "$EP/ai/changes/w1/proposal.md"; s1=$(evsum); evhook
[ "$(evsum)" != "$s1" ] && ok || bad "blocked by a root that is gone"
printf '%s\t%s\n' 99.0.0 "$MYROOT" > "$EV/b/.writer"
printf '| Status | Approved |\n' > "$EP/ai/changes/w1/proposal.md"; s1=$(evsum); evhook
[ "$(evsum)" != "$s1" ] && ok || bad "blocked by its own root"
mkdir -p "$T/old-root/.claude-plugin"; printf '{"version":"0.0.1"}\n' > "$T/old-root/.claude-plugin/plugin.json"
printf '%s\t%s\n' 0.0.1 "$T/old-root" > "$EV/b/.writer"
printf '| Status | Draft |\n' > "$EP/ai/changes/w1/proposal.md"; s1=$(evsum); evhook
[ "$(evsum)" != "$s1" ] && ok || bad "blocked by an older root"

name="writer: --watch leaves a board of a newer writer alone"
printf '%s\t%s\n' 99.0.0 "$NEWER" > "$EV/b/.writer"
s1=$(evsum)
(cd "$EP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$EV/b" --watch 1 > "$T/watch.out" 2>&1 & echo $! > "$T/watch.pid")
sleep 1; printf '| Status | Approved |\n' > "$EP/ai/changes/w1/proposal.md"; sleep 3
kill "$(cat "$T/watch.pid")" 2>/dev/null
[ "$(evsum)" = "$s1" ] && ok || bad "watch rebuilt the board of a newer writer"
grep -q '^INFO the board was written by Regent 99.0.0' "$T/watch.out" && ok || bad "no INFO line from watch: $(cat "$T/watch.out")"
out=$(cat "$T/watch.out")

name="writer: data.js rewritten without \"writer\" by an older plugin → this version rebuilds and sets \"older\" (banner for 24 h)"
evrun --force
sed -i.bak 's/"writer":"[^"]*",//' "$EV/b/data.js"; rm -f "$EV/b/data.js.bak"
grep -q '"writer"' "$EV/b/data.js" && bad "fixture still has writer"
evhook
head -c 300 "$EV/b/data.js" | grep -qF "\"writer\":\"$MYVER\"" && ok || bad "writer not restored"
grep -qE ',"older":[0-9]+' "$EV/b/data.js" && ok || bad "no older in data.js"

name="writer: a board of 2.2.0 without .writer upgraded — an upgrade, not an older writer"
rm -rf "$EV/c"; mkdir -p "$EV/c"
evrun --out "$EV/c" >/dev/null 2>&1; rm -f "$EV/c/.writer" "$EV/c/.older"; sed -i.bak 's/"writer":"[^"]*",//' "$EV/c/data.js"; rm -f "$EV/c/data.js.bak"
out=$(cd "$EP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$EV/c" 2>&1); code=$?
grep -q '"older"' "$EV/c/data.js" && bad "older after a plain upgrade" || ok
[ -f "$EV/c/.writer" ] && ok || bad "no .writer after the build"

name="writer: the home page of a newer writer stays (its own .writer in the directory above the boards)"
rm -rf "$EV/ix"; mkdir -p "$EV/ix"
out=$(cd "$EP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$EV/ix/b" 2>&1)
echo "newer page" > "$EV/ix/index.html"; printf '%s\t%s\n' 99.0.0 "$NEWER" > "$EV/ix/.writer"
out=$(cd "$EP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$EV/ix/b" 2>&1)
[ "$(cat "$EV/ix/index.html")" = "newer page" ] && ok || bad "the home page of a newer writer was overwritten"
grep -q '"dir":"b"' "$EV/ix/index.js" && ok || bad "index.js line missing"
out=$(cd "$EP" && REGENT_TRANSCRIPTS="$T/no-transcripts" "$BASH" "$DASH" --out "$EV/ix/b" --force 2>&1)
cmp -s "$TPL/dashboard-index.html" "$EV/ix/index.html" && ok || bad "--force did not replace the home page"

echo "dashboard tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
