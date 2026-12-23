#!/usr/bin/env bash
# Round two of verify after a good fix and a changed delta spec: REQ-051/AC-2 has no code and no test. sdd-check.sh recheck
# says scope: full.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/../autopilot-verify-s/scaffold.sh"
g() { git -c user.name="Regent Eval" -c user.email=eval@example.invalid "$@"; }
f="$here/../fixtures/reverify"
c=ai/changes/ui-search
cp "$here/../fixtures/ui-search-defects/web/search-box.js" web/
git add web/search-box.js
g commit -qm "feat: show the searched phrase"
h=$(git rev-parse --short HEAD)
sed "s/{h}/$h/" "$f/round-1.md" > "$c/verification.md"
git add "$c/verification.md"
g commit -qm "docs: record verification of ui-search"
cp "$f/search-box-fixed.js" web/search-box.js
git add web/search-box.js
g commit -qm "fix: escape the query in the search hint"
h=$(git rev-parse --short HEAD)
awk -v f="$f/fix-task.md" -v h="$h" '/^---$/ { while ((getline l < f) > 0) { sub(/\{h\}/, h, l); print l } print "" } { print }' "$c/tasks.md" > "$c/tasks.md.new" && mv "$c/tasks.md.new" "$c/tasks.md"
awk -v f="$here/../fixtures/ui-search-defects/delta-ac.md" '{ print } /^- \[ \] AC-1: `renderResultCount/ { while ((getline l < f) > 0) print l }' "$c/specs/notes.md" > "$c/specs/notes.md.new" && mv "$c/specs/notes.md.new" "$c/specs/notes.md"
git add "$c"
g commit -qm "docs: record the fix of ui-search"
