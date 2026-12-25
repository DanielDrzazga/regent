#!/bin/bash
# Tests for the smoke check (docs/autopilot.md#smoke-check): _smoke_note of scripts/autopilot/select.sh, the note of an MR
# whose Stage 8 could not run, and the commented smoke targets of templates/Makefile.node.template, uncommented and run
# against a small server (skipped without make, curl or node).
#
# Usage: bash scripts/tests/smoke-check.test.sh

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/../.."
T=$(mktemp -d "${TMPDIR:-/tmp}/smoke-check-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0; fail=0; name=""; out=""
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_eq()  { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
expect_has() { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }

# ================================================================== the note of the MR description
sed -n '/^_smoke_note() {/,/^}/p' "$ROOT/scripts/autopilot/select.sh" > "$T/note.sh"
. "$T/note.sh"
V="$T/verification.md"
row() { printf '| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 8 | Smoke Check | %s |\n\n' "$1"; }

name="✅, 🔴 and N/A give no note; neither does a file without the row"
for s in "✅" "🔴 /ping answers 500" "N/A — no runnable entry point"; do
  { row "$s"; printf '### Smoke by hand\n\n1. a step\n'; } > "$V"; out=$(_smoke_note "$V"); expect_eq "$out" ""
done
printf '| 1 | Tests | not run |\n' > "$V"; out=$(_smoke_note "$V"); expect_eq "$out" ""

name="not run: the reason, then the steps; the next section stays out"
{ printf '## Run 1\n\n'; row "⚠️ not run — no database (PostgreSQL) here"
  printf '### Smoke by hand (before the merge)\n\n1. `make dev`\n2. open /ping → pong\n\n### Issues\n\n- none\n'; } > "$V"
out=$(_smoke_note "$V")
expect_eq "$out" "**WARN** Smoke: not run — no database (PostgreSQL) here

By hand, before the merge:

1. \`make dev\`
2. open /ping → pong"

name="not run without steps, without a reason, in bold and capitals"
row "⚠️ not run — no browser" > "$V"; out=$(_smoke_note "$V"); expect_eq "$out" "**WARN** Smoke: not run — no browser"
printf '| 8 | **Smoke Check** | Not run |\n' > "$V"; out=$(_smoke_note "$V"); expect_eq "$out" "**WARN** Smoke: not run — no reason recorded"

name="a later round decides: ✅ after not run → no note; not run again → its reason and steps"
{ row "⚠️ not run — no browser"; printf '### Smoke by hand\n\n1. old\n\n## Re-verify 2\n\n'; } > "$T/r1"
{ cat "$T/r1"; row "✅ make smoke"; } > "$V"; out=$(_smoke_note "$V"); expect_eq "$out" ""
{ cat "$T/r1"; row "⚠️ not run — port 4173: EPERM"; printf '### Smoke by hand\n\n1. new\n'; } > "$V"; out=$(_smoke_note "$V")
expect_eq "$out" "**WARN** Smoke: not run — port 4173: EPERM

By hand, before the merge:

1. new"

# ================================================================== the template's targets
if command -v make >/dev/null 2>&1 && command -v curl >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
  mkdir -p "$T/app/dist"; cd "$T/app" || exit 1
  # the commented block, uncommented as /regent:init does it
  awk '/^# === Smoke check/ { on = 1; next } on && /^# ===/ { exit } on' "$ROOT/templates/Makefile.node.template" \
    | sed -n '/^# \.PHONY: smoke/,$p' | sed 's/^# //' > Makefile
  # a port the system says is free: a fixed or a PID-made one may belong to another program on the machine
  port=$(node -e 'const s = require("net").createServer().listen(0, () => { console.log(s.address().port); s.close(); })')
  export SMOKE_PORT=$port
  cat > dist/server.js <<'JS'
const http = require("http"), fs = require("fs");
fs.writeFileSync("pid", String(process.pid));
if (process.env.CRASH) { console.log("cannot find the config"); process.exit(1); }
http.createServer((q, r) => { r.statusCode = q.url === "/health" ? 200 : 404; r.end("ok"); }).listen(process.env.PORT);
JS
  stopped() { ! kill -0 "$(cat pid)" 2>/dev/null; }

  name="template: smoke starts the application, walks the path and stops it"
  out=$(make -s smoke 2>&1); expect_eq "$?" 0
  expect_has "smoke: http://localhost:$port/health answers"
  stopped && ok || bad "the application is still running"

  name="template: an application that dies → non-zero, its log shown"
  out=$(CRASH=1 make -s smoke 2>&1); [ $? -ne 0 ] && ok || bad "exit 0"
  expect_has "the application stopped:"; expect_has "cannot find the config"

  name="template: a taken port → smoke-ready names it, smoke starts nothing; the other server lives on"
  PORT=$port node dist/server.js & other=$!
  i=0; until curl -fs -o /dev/null "http://localhost:$port/health" || [ $i -ge 50 ]; do i=$((i + 1)); sleep 0.1; done
  rm -f pid
  out=$(make -s smoke-ready 2>&1); [ $? -ne 0 ] && ok || bad "exit 0"
  expect_has "port $port: EADDRINUSE"
  out=$(make -s smoke 2>&1); [ $? -ne 0 ] && ok || bad "exit 0"
  [ ! -e pid ] && ok || bad "smoke started the application"
  kill -0 "$other" 2>/dev/null && ok || bad "smoke ended a server it did not start"
  kill "$other" 2>/dev/null; wait "$other" 2>/dev/null
else
  echo "SKIP the template's targets: make, curl or node missing"
fi

echo "smoke-check.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
