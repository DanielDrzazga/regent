#!/usr/bin/env bash
# Unattended rework (tag autopilot-train): the verify scaffold (ui-search implemented on its branch), then the state
# scripts/autopilot.sh starts a rework round from — the change delivered with a PASS on regent/ui-search (tag
# rework-start) — and the runner's files of round 1 in .autopilot/ (excluded from git), from
# ../fixtures/rework-round-1: review.md with one remark that is right (a missing 112 case for REQ-051/AC-1) and one
# that contradicts REQ-051/AC-1 (the text for 0), review.ids, and ci.md (the pipeline did not fail).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/../scaffold.sh"
g() { git -c user.name="Regent Eval" -c user.email=eval@example.invalid "$@"; }
git branch -m regent/ui-search
v=ai/changes/ui-search/verification.md
cat > "$v" <<EOF
# Verification: ui-search

Verdict: PASS
Date: 2026-11-16
Commit HEAD: $(git rev-parse HEAD)

| # | Stage | Status |
|---|-------|--------|
| 1 | Tests | ✅ |
| 2 | Spec Compliance | ✅ |
| 3 | Code Review | ✅ |
| 4 | Test Verification | ✅ |
| 6 | Security Review | ✅ |

## AC coverage (from Stage 2)

| REQ/AC | Test | Status |
|--------|------|--------|
| REQ-050/AC-1 | test/web-search-box.test.js › search box is a labelled search form with the current query | ✅ |
| REQ-050/AC-2 | test/web-search-box.test.js › typing sets the query and clearing empties it | ✅ |
| REQ-051/AC-1 | test/web-result-count.test.js › result count uses Polish plural forms | ✅ |
EOF
git add "$v"
g commit -qm "docs: verify ui-search"
git tag rework-start
mkdir -p .autopilot
printf '.autopilot/\n' >> .git/info/exclude
cp "$here/../fixtures/rework-round-1/review.md" "$here/../fixtures/rework-round-1/review.ids" \
  "$here/../fixtures/rework-round-1/ci.md" .autopilot/
