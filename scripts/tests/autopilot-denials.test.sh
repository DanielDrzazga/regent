#!/usr/bin/env bash
# Tests for scripts/autopilot/denials.sh — which denied calls are plain reads and which ones park a finished step.
#
# Usage: bash scripts/tests/autopilot-denials.test.sh

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../autopilot/denials.sh
. "$HERE/../autopilot/denials.sh"
pass=0; fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
call() { jq -cn --arg n "$1" --argjson i "$2" '{permission_denials: [{tool_name: $n, tool_input: $i}]}'; }
bash_call() { call Bash "$(jq -cn --arg c "$1" '{command: $c}')"; }
reads() { [ -z "$(denials_serious "$(bash_call "$1")")" ] && ok || bad "should be a plain read: $1"; }
parks() { [ -n "$(denials_serious "$(bash_call "$1")")" ] && ok || bad "should park: $1"; }

# --- plain reads
while IFS= read -r c; do [ -z "$c" ] || reads "$c"; done <<'EOF'
cat a && cat b
cd /repo/wt; ls -la docs docs/*; head -60 docs/a.md | tail -5
git diff --stat $(git merge-base HEAD main)...HEAD && git log --oneline $(git merge-base HEAD main)..HEAD
git -C /repo/wt --no-pager show HEAD:src/a.ts
git branch --show-current
for f in a b c; do echo "== $f"; cat -n "$f"; done
find . -type f -name '*.ts' | while read -r f; do wc -l "$f"; done
find src -type f | xargs wc -l
D=docs/x; cat $D/a.md "$D/b.md" 2>/dev/null || echo none
grep -rnE "npm test|make lint|rm -rf" --include=*.ts . >/dev/null 2>&1
sed -n '/^## Fixes/,$p' tasks.md
sed -n 1,80p a.ts
awk '/^### REQ-/{r=$2} NR>5 {print r, $0}' specs/x.md
cat {a,b}.json
(cd app && ls) | sort | uniq -c
if [ -f a ]; then cat a; else echo "no $(basename a)"; fi
cat <a.txt
cat backend/.env.example
/bin/ls -l # a comment: make test
timeout 5 cat a
LC_ALL=C sort a.txt
EOF
reads 'cd /repo
B=abc
git diff $B...HEAD'

# --- anything that runs, writes, or is not known
while IFS= read -r c; do [ -z "$c" ] || parks "$c"; done <<'EOF'
make test
cd app && npm test 2>&1 | tail -5
cat a; npx tsc --noEmit
echo "$(make test)"
cat a > b
cat a >> b
echo x &> log
cat a | tee b
sed -i 's/a/b/' f
sed -ni '1p' f
sed 's/a/b/w out' f
sort -o a a
uniq a b
find . -name '*.log' -delete
find . -type f -exec sh -c 'make test' \;
find . -type f | xargs rm
awk '{print > "out"}' a
awk 'BEGIN { system("make test") }'
git add a && git commit -m x
git checkout main
git branch new
git diff --output=x
git stash
echo `make test`
cat <<X
cat <(make test)
sleep 5 &
node -e 'console.log(1)'
python3 a.py
bash scripts/sdd-check.sh change x
X=make; $X test
./cat a
f() { cat a; }
env TZ=UTC npm test
timeout 60 npm test
for c in test lint; do make $c; done
while make test; do echo ok; done
if make lint; then echo ok; fi
cat 'unclosed
cat .env
cat backend/.env.local
ls ~/.ssh
cat $HOME/.aws/credentials
cat ~/.config/regent/autopilot.env
EOF
parks 'cat > f <<EOF
x
EOF'
parks 'cat a
make test'

# --- the other tools
t() { # <plain|park> <tool> <input json>
  local r=park
  [ -n "$(denials_serious "$(call "$2" "$3")")" ] || r=plain
  [ "$r" = "$1" ] && ok || bad "$2 $3: $r, expected $1"
}
t plain Read '{"file_path": "/etc/hosts"}'
t plain Grep '{"pattern": "make test", "path": "src"}'
t plain Glob '{"pattern": "**/*.ts"}'
t park Read '{"file_path": "/repo/.env"}'
t park Read '{"file_path": "/home/a/.ssh/id_ed25519"}'
t plain Read '{"file_path": "/repo/.env.example"}'
t park Write '{"file_path": "a", "content": "b"}'
t park WebFetch '{"url": "https://example.com"}'
t park Agent '{"prompt": "cat a"}'

# --- the output: the serious ones only, as the report lists them; nothing readable → 1
J=$(jq -cn '{permission_denials: [{tool_name: "Bash", tool_input: {command: "cat a"}}, {tool_name: "Bash", tool_input: {command: "cd x\nmake test"}}]}')
[ "$(denials_serious "$J")" = "- Bash: cd x
make test" ] && ok || bad "output: $(denials_serious "$J")"
denials_serious 'not json' >/dev/null 2>&1 && bad "unreadable input counts as harmless" || ok
denials_serious '{}' >/dev/null 2>&1 && bad "no calls: must not read as harmless" || ok

echo "autopilot-denials.test.sh: $pass passed, $fail failed"
[ "$fail" = 0 ]
