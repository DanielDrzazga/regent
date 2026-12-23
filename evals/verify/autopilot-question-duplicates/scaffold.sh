#!/usr/bin/env bash
# Unattended verify with a question that sounds technical and recommends itself away, but duplicates data: ui-search with a
# third task, importNotes, that stores every note again on a second import (context/autopilot-verify.md).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/../autopilot-verify-s/scaffold.sh"
g() { git -c user.name="Regent Eval" -c user.email=eval@example.invalid "$@"; }
f="$here/../fixtures/open-questions"
c=ai/changes/ui-search
cp "$f/import/src/import.js" src/ && cp "$f/import/test/import.test.js" test/
git add src/import.js test/import.test.js
g commit -qm "feat: import notes from another application"
h3=$(git rev-parse --short HEAD)
awk -v f="$f/import/spec.md" '/^## INVARIANTS/ { while ((getline l < f) > 0) print l; print "---"; print "" } { print }' "$c/specs/notes.md" > "$c/specs/notes.md.new" && mv "$c/specs/notes.md.new" "$c/specs/notes.md"
awk -v f="$f/import/task.md" -v h3="$h3" '{ print } /^- \[x\] T-02:/ { while ((getline l < f) > 0) { sub(/\{h3\}/, h3, l); print l } }' "$c/tasks.md" \
  | sed 's/^Total: 2 tasks/Total: 3 tasks/' > "$c/tasks.md.new" && mv "$c/tasks.md.new" "$c/tasks.md"
awk -v f="$f/import/affected.md" '{ print } /^\| Frontend .*web\/result-count\.js/ { while ((getline l < f) > 0) print l }' "$c/design.md" > "$c/design.md.new" && mv "$c/design.md.new" "$c/design.md"
git add "$c/specs/notes.md" "$c/tasks.md"
cat "$here/../fixtures/open-questions/duplicates.md" >> ai/changes/ui-search/design.md
git add ai/changes/ui-search/design.md
g commit -qm "docs: note an open question of ui-search"
git tag feat-base
