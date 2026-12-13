#!/usr/bin/env bash
# Unattended verify of an S change (tags autopilot-train, route-s): the verify scaffold (ui-search, Size S, both tasks
# done and traced on its branch), then the state scripts/autopilot.sh starts a verify step from — the change branch
# regent/ui-search and an .autopilot/ that git does not see (info/exclude).
set -eu
bash "$(dirname "$0")/../scaffold.sh"
git branch -m regent/ui-search
mkdir -p .autopilot
printf '.autopilot/\n' >> .git/info/exclude
