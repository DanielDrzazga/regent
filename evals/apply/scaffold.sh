#!/usr/bin/env bash
# Shared scaffold of the apply cases: the notes-app test project in the eval sandbox dir.
# Called by every case's scaffold.sh (the eval accepts only a script from the case dir).
# TRACKED mode (context/sdd.md): /regent:propose commits the artifacts after approve, so the start
# state is a code commit plus a "docs: propose" commit of ai/; apply commits only code, tests and tasks.md.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cp -R "$here/fixtures/notes-app/." .
git init -q -b main .
git add -A -- . ':(exclude)ai'
git -c user.name="Regent Eval" -c user.email=eval@example.invalid commit -qm "chore: notes-app test project"
if [ -d ai ]; then
  git add -A -- ai
  git -c user.name="Regent Eval" -c user.email=eval@example.invalid commit -qm "docs: propose change"
fi
