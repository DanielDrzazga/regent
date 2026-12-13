#!/usr/bin/env bash
# Tests for scripts/hooks/git-guard.sh — PreToolUse hook JSON on stdin, expected exit code;
# scope: SDD project (<dir of .claude/regent.conf, ai by default>/docs/), non-SDD project, GIT_GUARD_FORCE.
# Usage: bash scripts/tests/git-guard.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HOOK="$(cd "$(dirname "$0")" && pwd)/../hooks/git-guard.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/git-guard.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sdd/ai/docs" "$T/plain"
PROJECT="$T/sdd"
pass=0
fail=0

# expect <code> <command> [description]
expect() {
  json=$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s","description":"%s"}}' "$2" "${3:-}")
  printf '%s' "$json" | CLAUDE_PROJECT_DIR="$PROJECT" "$BASH" "$HOOK" >/dev/null 2>&1
  code=$?
  if [ "$code" -eq "$1" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: '$2' → code $code, expected $1"; fi
}

# blocked
expect 2 'git add .'
expect 2 'git add -A'
expect 2 'git add --all'
expect 2 'git add -u'
expect 2 'git add . && git commit -m \"x\"'
expect 2 'cd app && git add .'
expect 2 'git -C repo add -A'
expect 2 'git commit -am \"fix\"'
expect 2 'git commit -a -m \"fix\"'
expect 2 'git commit -m \"x\" --no-verify'
expect 2 'git push --no-verify'
expect 2 'git commit -n -m \"x\"'
expect 2 'git commit --all -m x'
expect 2 'git add ./'
expect 2 'git add :/'
expect 2 'git add -Av'
expect 2 'git -c core.autocrlf=false add .'
expect 2 'git -c core.hooksPath=/dev/null commit -m x'
expect 2 'git -c core.hookspath=/dev/null commit -m x'
expect 2 'git -c CORE.HOOKSPATH=x push'
expect 2 'git -c core.hooksPath commit -m x'
expect 2 'git -C repo -c core.hooksPath=/dev/null commit -m x'
expect 2 'git --config-env=core.hooksPath=HP commit -m x'
expect 2 'git status && git -c core.hooksPath=/tmp/h push'

# drift variants: add-everything spelled differently, git by path, global options, abbreviations
expect 2 'git add *'
expect 2 'git add \".\"'
expect 2 "git add ':/'"
expect 2 'git add ..'
expect 2 'git add ../'
expect 2 'git stage .'
expect 2 'git stage -A'
expect 2 '/usr/bin/git add .'
expect 2 '/opt/homebrew/bin/git add .'
expect 2 'git --no-pager add .'
expect 2 'git -C . add .'
expect 2 'git --git-dir=.git --work-tree=. add -A'
expect 2 'git commit . -m x'
expect 2 'git commit -m x .'
expect 2 'git commit --no-verif -m x'
expect 2 'git commit --no-veri -m x'
expect 2 'git config core.hooksPath /dev/null'
expect 2 'git config --local core.hooksPath .nohooks'
expect 2 'git commit -vn -m x'

# allowed
expect 0 'git commit -uno -m x'
expect 0 'git commit -m n'
expect 0 'git add src/.' 'a subdirectory is a deliberate scope, not add-everything'
expect 0 'git add src/*.ts'
expect 0 'git config --get core.hooksPath'
expect 0 'git config --unset core.hooksPath'
expect 0 'git add src/a.ts tests/a.test.ts'
expect 0 'git add ./src/a.ts'
expect 0 'git commit -m \"feat: add login\"'
expect 0 'git commit --amend -m \"x\"'
expect 0 'git status'
expect 0 'ls -A'
expect 0 'git status' 'checking state before git add .'
expect 0 'echo \"--no-verify is a bad idea\"'
expect 0 'git commit -m \"drop -a flag\"'
expect 0 'git add \"src/a b.ts\" src/c.ts'
expect 0 'git commit -m \"x\" --no-edit'
expect 0 'git -c core.autocrlf=false commit -m x'
expect 0 'git config --get core.hooksPath'

# AI attribution in commit or PR text — checked in data (quotes, heredoc)
expect 2 'git commit -m \"feat: x\n\nCo-Authored-By: Claude <noreply@anthropic.com>\"'
expect 2 'git commit -m \"feat: x\n\nco-authored-by: claude opus\"'
expect 2 "git commit -F - <<'EOF'\nfeat: x\n\nCo-Authored-By: Claude Opus <noreply@anthropic.com>\nEOF"
expect 2 "git commit -m \\\"\$(cat <<'EOF'\nfeat: x\n\nGenerated with [Claude Code](https://claude.com/claude-code)\nEOF\n)\\\""
expect 2 'git commit -m \"fix: y\n\nhttps://claude.ai/code/session_abc\"'
expect 2 'git -C repo commit -m \"x\n\nnoreply@anthropic.com\"'
expect 2 'gh pr create --title x --body \"description\n\nGenerated with Claude Code\"'
expect 2 'git merge --no-ff -m \"merge\n\nCo-Authored-By: Claude\" feat/x'
expect 0 'git commit -m \"feat: x\n\nCo-Authored-By: John Smith <john@example.com>\"'
expect 0 'git commit -m \"docs: describe the Co-Authored-By trailer ban\"'
expect 0 'echo \"Co-Authored-By: Claude\"'
expect 0 'git log --grep \"Co-Authored-By: Claude\"'
expect 0 'gh pr view 12'

# multiple lines: each line is a separate command; heredoc, quote and comment bodies are data
expect 0 'git commit -q -m init\ntmux new-session -d -s s -n lead'
expect 0 "cat > file <<'EOF'\nDo not use git add . or git commit -n\nEOF"
expect 0 'cat > file <<\"EOF\"\ngit add -A\nEOF'
expect 0 'cat <<EOF > file\ngit commit -a\nEOF\ngit status'
expect 0 'cat <<-EOF\n\tgit add .\n\tEOF\ngit status'
expect 0 'git commit -m \"feat: x\n\ndescription -n and -a\"'
expect 0 'git commit -m \"quote \\\" -n\"'
expect 0 "# don't stage everything\ngit status"
expect 0 'git commit -F - <<< \"msg -n\"'
expect 2 'cat > f <<EOF\ntext\nEOF\ngit add .'
expect 2 'git commit -n -F - <<EOF\nmsg\nEOF'
expect 2 'cat <<EOF && git add .\nx\nEOF'
expect 2 "# don't\ngit add .\necho 'x'"
expect 2 'git commit \\\n-n -m x'
expect 2 'cat <<< \"x\"\ngit add .'
expect 2 'echo $((1<<2))\ngit add .'
expect 2 'cat <<EOF\ngit add .'
expect 2 'git commit -m \"x -n'

# push: a force push and a push to the default branch are blocked; a feature branch passes
expect 2 'git push --force'
expect 2 'git push -f origin feat/x'
expect 2 'git push -uf origin feat/x'
expect 2 'git push --force origin feat/x'
# lease to a change branch passes (the permission rules decide); any force to the default branch is blocked
expect 0 'git push origin feat/x --force-with-lease'
expect 0 'git push --force-with-lease=feat/x:abc123 origin feat/x'
expect 0 'git push --force-with-lease --force-if-includes origin feat/x'
expect 2 'git push --force-with-lease origin main'
expect 2 'git push --force-if-includes origin HEAD:master'
expect 2 'git push --force-with-lease --all origin'
expect 2 'git push origin +feat/x'
expect 2 'git push origin main'
expect 2 'git push origin master'
expect 2 'git push -u origin HEAD:main'
expect 2 'git push origin feat/x:main'
expect 2 'git push origin refs/heads/main'
expect 2 'git push origin --delete main'
expect 2 'git push origin :main'
expect 2 'git push --all origin'
expect 2 '/usr/bin/git -C repo push origin main'
expect 2 'git fetch && git push origin main'
expect 0 'git push origin feat/x'
expect 0 'git push -u origin feature/login'
expect 0 'git push -o merge_request.create -o merge_request.target=master origin fix/x'
expect 0 'git push origin maintenance'
expect 0 'git push origin main-fix'
expect 0 'git push --tags origin'
expect 0 'git commit -m \"do not push --force to main\"'
expect 0 'echo \"git push --force\"'
# no refspec: the current branch decides; origin/HEAD names a default branch other than main/master
R="$T/repo"; mkdir -p "$R/ai/docs"
git -C "$R" -c init.defaultBranch=main init -q
git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$R" update-ref refs/remotes/origin/develop HEAD
git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop
SAVED=$PROJECT; PROJECT=$R
expect 2 'git push'
expect 2 'git push -u origin HEAD'
expect 2 'git push origin develop'
expect 2 'git push --force-with-lease'
# .claude/regent.conf: protect_default_branch=off lets a non-force push to the default branch through; force stays blocked
mkdir -p "$R/.claude"; printf '# settings\nversion=1.0.0\nprotect_default_branch = off\n' > "$R/.claude/regent.conf"
expect 0 'git push origin main'
expect 0 'git push'
expect 2 'git push --force origin main'
expect 2 'git push --force-with-lease origin main'
expect 2 'git push origin +main'
mkdir -p "$R/.claude"; printf 'protect_default_branch=on\n' > "$R/.claude/regent.conf"
expect 2 'git push origin main'
mkdir -p "$R/.claude"; printf 'other=off\n' > "$R/.claude/regent.conf"
expect 2 'git push origin main'
rm -f "$R/.claude/regent.conf"
git -C "$R" checkout -q -b feat/y
expect 0 'git push'
expect 0 'git push -u origin HEAD'
expect 0 'git push --force-with-lease'
PROJECT=$SAVED

# scope: outside an SDD project lets through, GIT_GUARD_FORCE=1 enforces
PROJECT="$T/plain"
expect 0 'git add .' 'project without ai/docs'
expect 0 'git commit -m \"x\" --no-verify' 'project without ai/docs'
export GIT_GUARD_FORCE=1
expect 2 'git add .' 'project without ai/docs, GIT_GUARD_FORCE=1'
unset GIT_GUARD_FORCE
# scope follows dir of .claude/regent.conf: <dir>/docs makes the project SDD; ai/docs next to another dir does not
mkdir -p "$T/moved/docs/sdd/docs" "$T/stale/ai/docs"
mkdir -p "$T/moved/.claude" "$T/stale/.claude"; printf 'dir=docs/sdd\n' > "$T/moved/.claude/regent.conf"; printf 'dir=docs/sdd\n' > "$T/stale/.claude/regent.conf"
PROJECT="$T/moved"; expect 2 'git add .' 'dir=docs/sdd with docs/sdd/docs'
PROJECT="$T/stale"; expect 0 'git add .' 'dir=docs/sdd without docs/sdd/docs, ai/docs present'
mkdir -p "$T/stale/.claude"; printf 'dir=../x\n' > "$T/stale/.claude/regent.conf"; expect 2 'git add .' 'an invalid dir falls back to ai'
PROJECT="$T/plain"
# without CLAUDE_PROJECT_DIR the current directory decides
code=$(cd "$T/sdd" && printf '%s' '{"tool_input":{"command":"git add ."}}' | env -u CLAUDE_PROJECT_DIR "$BASH" "$HOOK" >/dev/null 2>&1; echo $?)
if [ "$code" -eq 2 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: no CLAUDE_PROJECT_DIR in an SDD project → code $code, expected 2"; fi

# the conf reader library missing (broken install): no shell errors, defaults hold, every block still fires
NL="$T/nolib/scripts/hooks"; mkdir -p "$NL"; cp "$HOOK" "$NL/git-guard.sh"
nolib() {
  json=$(printf '{"tool_input":{"command":"%s"}}' "$2")
  err=$(printf '%s' "$json" | CLAUDE_PROJECT_DIR="$R" "$BASH" "$NL/git-guard.sh" 2>&1 >/dev/null); code=$?
  if [ "$code" -eq "$1" ] && ! printf '%s' "$err" | grep -qE 'No such file|command not found'; then pass=$((pass + 1))
  else fail=$((fail + 1)); echo "FAIL (no library): '$2' → code $code, expected $1; stderr: $err"; fi
}
mkdir -p "$R/.claude"; printf 'protect_default_branch=off\n' > "$R/.claude/regent.conf"
nolib 2 'git push origin main'
nolib 2 'git push --force origin feat/x'
nolib 2 'git add .'
nolib 0 'git push origin feat/x'
rm -f "$R/.claude/regent.conf"

echo "git-guard tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
