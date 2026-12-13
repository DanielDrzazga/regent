#!/usr/bin/env bash
# Unattended apply (tag autopilot-train): the apply scaffold, then the change branch that
# scripts/autopilot.sh checks out before an apply step.
set -eu
bash "$(dirname "$0")/../scaffold.sh"
git switch -q -c regent/note-search
