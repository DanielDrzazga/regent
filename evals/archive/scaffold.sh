#!/usr/bin/env bash
# Scaffold of the archive cases: notes-app from the apply set with ui-search as the only change, done and
# verified on the feat/ui-search branch in TRACKED mode — main holds the code, ai/specs and ai/docs; the
# branch holds the committed change artifacts, a commit per task with the tasks.md trace and a
# verification.md with Verdict: PASS. The working tree is clean. Called by the case's scaffold.sh.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cp -R "$here/../apply/fixtures/notes-app/." .
for d in ai/changes/*; do [ "$d" = ai/changes/ui-search ] || rm -rf "$d"; done
git init -q -b main .
# TRACKED regardless of the machine: a global excludes file that ignores /ai/ would turn the case LOCAL.
git config core.excludesFile /dev/null
g() { git -c user.name="Regent Eval" -c user.email=eval@example.invalid "$@"; }
git add -A -- . ':(exclude)ai/changes'
g commit -qm "chore: notes-app test project"
git checkout -q -b feat/ui-search
git add ai/changes/ui-search
g commit -qm "docs: propose ui-search"
done_dir="$here/../verify/fixtures/ui-search-done"
cp "$done_dir/web/search-box.js" web/ && cp "$done_dir/test/web-search-box.test.js" test/
git add web/search-box.js test/web-search-box.test.js
g commit -qm "feat: add the search box"
h1=$(git rev-parse --short HEAD)
cp "$done_dir/web/result-count.js" web/ && cp "$done_dir/test/web-result-count.test.js" test/
git add web/result-count.js test/web-result-count.test.js
g commit -qm "feat: add the result count with Polish plural forms"
h2=$(git rev-parse --short HEAD)
t=ai/changes/ui-search/tasks.md
awk -v h1="$h1" -v h2="$h2" '
  /^- \[ \] T-01:/ { sub(/^- \[ \] /, "- [x] "); $0 = $0 " ✅ (commit: " h1 " · tests: AC-1 → test/web-search-box.test.js › search box is a labelled search form with the current query; AC-2 → test/web-search-box.test.js › typing sets the query and clearing empties it)" }
  /^- \[ \] T-02:/ { sub(/^- \[ \] /, "- [x] "); $0 = $0 " ✅ (commit: " h2 " · tests: AC-1 → test/web-result-count.test.js › result count uses Polish plural forms)" }
  { print }' "$t" > "$t.new" && mv "$t.new" "$t"
git add "$t"
g commit -qm "docs: record the ui-search task trace"
head=$(git rev-parse --short HEAD)
cat > ai/changes/ui-search/verification.md <<VER
# Verification: ui-search

Verdict: PASS
Date: 2026-10-02
Commit HEAD: $head

| # | Stage | Status |
|---|-------|--------|
| 1 | Tests | ✅ |
| 2 | Spec Compliance | ✅ |
| 3 | Code Review | ✅ |
| 4 | Test Verification | ✅ |
| 5 | DB Review | N/A |
| 6 | Security Review | ✅ |
| 7 | Observability Sync | N/A |
| 8 | Smoke Check | N/A — UI components without a running app |
| 9 | Git & Release | ✅ |

## AC coverage (from Stage 2)
| REQ/AC | Test | Status |
|--------|------|--------|
| REQ-050/AC-1 | test/web-search-box.test.js › search box is a labelled search form with the current query | ✅ |
| REQ-050/AC-2 | test/web-search-box.test.js › typing sets the query and clearing empties it | ✅ |
| REQ-051/AC-1 | test/web-result-count.test.js › result count uses Polish plural forms | ✅ |

## Issues
- none
VER
git add ai/changes/ui-search/verification.md
g commit -qm "docs: record verification of ui-search"
