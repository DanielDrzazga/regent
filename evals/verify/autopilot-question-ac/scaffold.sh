#!/usr/bin/env bash
# Unattended verify with an open question that would change an approved AC and what the user reads (context/autopilot-verify.md).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/../autopilot-verify-s/scaffold.sh"
g() { git -c user.name="Regent Eval" -c user.email=eval@example.invalid "$@"; }
cat "$here/../fixtures/open-questions/ac.md" >> ai/changes/ui-search/design.md
git add ai/changes/ui-search/design.md
g commit -qm "docs: note an open question of ui-search"
git tag feat-base
