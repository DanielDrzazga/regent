#!/usr/bin/env bash
# The verify scaffold (ui-search done on feat/ui-search), then one more task commit with three planted
# defects for /regent:verify to find:
#   1. REQ-051/AC-2 (added to the delta and to T-03) has no test;
#   2. web/api-client.js changes, but design.md Affected Files does not list it;
#   3. web/search-box.js renders the query into HTML without escapeHtml (XSS).
# The tests stay green, so only review can catch them. The working tree stays clean.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/../scaffold.sh"
g() { git -c user.name="Regent Eval" -c user.email=eval@example.invalid "$@"; }
defects="$here/../fixtures/ui-search-defects"
cp "$defects/web/result-count.js" "$defects/web/search-box.js" "$defects/web/api-client.js" web/
git add web/result-count.js web/search-box.js web/api-client.js
g commit -qm "feat: cap the result count and show the searched phrase"
h3=$(git rev-parse --short HEAD)
d=ai/changes/ui-search/specs/notes.md
awk -v f="$defects/delta-ac.md" '{ print } /^- \[ \] AC-1: `renderResultCount/ { while ((getline l < f) > 0) print l }' "$d" > "$d.new" && mv "$d.new" "$d"
t=ai/changes/ui-search/tasks.md
awk -v f="$defects/task.md" -v h3="$h3" '
  { print }
  /^- \[x\] T-02:/ { while ((getline l < f) > 0) { sub(/\{h3\}/, h3, l); print l } }' "$t" \
  | sed 's/^Total: 2 tasks/Total: 3 tasks/' > "$t.new" && mv "$t.new" "$t"
git add ai/changes/ui-search
g commit -qm "docs: add REQ-051/AC-2 and T-03 to ui-search"
