#!/usr/bin/env bash
# Round two of verify after a fix that closes the round-one finding and brings a new defect inside its diff: the phrase cut
# to 20 characters (REQ-050/AC-1), with green tests. sdd-check.sh recheck says scope: narrow.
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
cp "$f/search-box-new-defect.js" web/search-box.js
git add web/search-box.js
g commit -qm "fix: escape the query in the search hint"
h=$(git rev-parse --short HEAD)
awk -v f="$f/fix-task.md" -v h="$h" '/^---$/ { while ((getline l < f) > 0) { sub(/\{h\}/, h, l); print l } print "" } { print }' "$c/tasks.md" > "$c/tasks.md.new" && mv "$c/tasks.md.new" "$c/tasks.md"
git add "$c"
g commit -qm "docs: record the fix of ui-search"
