#!/usr/bin/env bash
# Shared scaffold of the unattended propose cases (tag autopilot-train, context/autopilot.md): the propose
# scaffold, then what scripts/autopilot.sh prepares before a propose step — the change branch
# regent/<change> and the issue text in .autopilot/issue.md, which git does not see (info/exclude).
# Usage (from a case's scaffold.sh): scaffold-autopilot.sh <change> <issue file>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
change=$1; issue=$2
bash "$here/scaffold.sh"
# Autopilot runs on a project whose ai/ is already on the base branch, and ai/docs/ is a protected path the
# session must not commit: put ai/ into the start commit (main keeps one commit).
git add -f -- ai
git -c user.name="Regent Eval" -c user.email=eval@example.invalid commit -q --amend --no-edit
git switch -q -c "regent/$change"
mkdir -p .autopilot
printf '.autopilot/\n' >> .git/info/exclude
cp "$issue" .autopilot/issue.md
