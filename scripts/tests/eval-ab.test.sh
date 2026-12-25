#!/usr/bin/env bash
# Tests of scripts/eval-ab.sh — the model options of the A/B (--base-model / --candidate-model): which case.yaml
# files of which side get `model:`, the base cache key and the ab.tsv row. A temp repo with a three-case eval set
# and the real eval-ab.sh / eval-score.sh; a fake `claude` first on PATH (by absolute path) records the models the
# cases of each side carry and writes a result JSON. Also the stop at a usage limit (exit 4). No model, no real eval.
# Usage: bash scripts/tests/eval-ab.test.sh      (exit 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
unset EVAL_CLEAN_HOME EVAL_KEEP_TRACES CLAUDE_CODE_OAUTH_TOKEN
HERE=$(cd "$(dirname "$0")" && pwd)
command -v jq >/dev/null 2>&1 || { echo "eval-ab.test.sh: SKIP (no jq)"; exit 0; }
T=$(mktemp -d "${TMPDIR:-/tmp}/eval-ab-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd "$T" && pwd -P)
pass=0
fail=0
name=""
out=""
code=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_eq()   { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }

mkdir -p "$T/home" "$T/bin" "$T/tmp"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = master\n' > "$T/home/.gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$T/home/.config" TMPDIR="$T/tmp"

# The fake claude: `claude plugin eval <plugin> … --json <out> …` — one line per case.yaml of the side's worktree
# (`<side> <set>/<case> <its model line>`) in $T/models.log, then a result JSON of two runs per case
cat > "$T/bin/claude" <<EOF
#!/bin/bash
[ "\$1 \$2" = "plugin eval" ] || { echo "fake claude: unexpected \$*" >&2; exit 9; }
plugin=\$3; json=""
while [ \$# -gt 0 ]; do [ "\$1" = --json ] && json=\$2; shift; done
side=\$(basename "\$plugin")
for f in \$(cd "\$plugin/evals" && find . -name case.yaml | LC_ALL=C sort); do
  c=\${f#./}; c=\${c%/case.yaml}
  echo "\$side \$c \$(grep -E '^  model:' "\$plugin/evals/\$f" | sed 's/^ *//')" >> "$T/models.log"
done
echo "\$side" >> "$T/runs.log"
if [ "\$side" = "\${FAKE_LIMIT:-}" ]; then
  jq -n --arg e "\$FAKE_LIMIT_TEXT" '{cases: [{name: "x-one", arms: {with: [
    {score: 1, costUsd: 1.0, durationSeconds: 100, graders: [{name: "g", passed: true}]},
    {score: 0, costUsd: 0.2, durationSeconds: 9, error: \$e, graders: []}]}}]}' > "\$json"
  exit 0
fi
jq -n '{cases: [{name: "x-one", arms: {with: [
  {score: 1, costUsd: 1.0, durationSeconds: 100, graders: [{name: "g", passed: true}]},
  {score: 1, costUsd: 1.1, durationSeconds: 110, graders: [{name: "g", passed: true}]}]}}]}' > "\$json"
exit 0
EOF
chmod +x "$T/bin/claude"

# The repo: the scripts, a three-case eval set — two cases of the tag route-s (one with a model line, one without),
# one case outside it
R="$T/repo"
mkdir -p "$R/scripts" "$R/evals/propose/a-in" "$R/evals/apply/b-in" "$R/evals/verify/c-out"
cp "$HERE/../eval-ab.sh" "$HERE/../eval-score.sh" "$R/scripts/"
printf 'evals/results/\n' > "$R/.gitignore"
cat > "$R/evals/propose/a-in/case.yaml" <<'EOF'
schema_version: "1.0"
name: propose-a-in
tags: [propose, route-s]
execution:
  prompt: "/regent:propose a"
  model: sonnet
  max_turns: 10
graders:
  - name: g
    type: regex
    target: last_message
    pattern: "x"
EOF
cat > "$R/evals/apply/b-in/case.yaml" <<'EOF'
schema_version: "1.0"
name: apply-b-in
tags: [apply, autopilot-train, route-s]
execution:
  prompt: "/regent:apply b"
  max_turns: 10

graders:
  - name: g
    type: regex
    target: last_message
    pattern: "x"
EOF
cat > "$R/evals/verify/c-out/case.yaml" <<'EOF'
schema_version: "1.0"
name: verify-c-out
tags: [verify, route-sx]
execution:
  prompt: "/regent:verify c"
  model: sonnet
graders:
  - name: g
    type: regex
    target: last_message
    pattern: "x"
EOF
git -C "$R" init -q
git -C "$R" add .gitignore scripts/eval-ab.sh scripts/eval-score.sh evals/propose/a-in/case.yaml evals/apply/b-in/case.yaml \
  evals/verify/c-out/case.yaml
git -C "$R" commit -q -m init
ORIG_A=$(cat "$R/evals/propose/a-in/case.yaml"); ORIG_B=$(cat "$R/evals/apply/b-in/case.yaml")

# ab [options…]: eval-ab.sh master master route-s --runs 2 [options…] in the repo, the fake claude first on PATH.
# Both sides score the same (the fake's result), so a finished A/B decides discard: exit 1
ab() {
  rm -f "$T/models.log" "$T/runs.log"
  out=$(cd "$R" && env PATH="$T/bin:$PATH" bash scripts/eval-ab.sh master master route-s --runs 2 "$@" 2>&1)
  code=$?
}
model_of() { awk -v s="$1" -v c="$2" '$1 == s && $2 == c { $1 = ""; $2 = ""; sub(/^ +/, ""); print; exit }' "$T/models.log"; }

name="--candidate-model sonnet: the candidate's cases of the tag say model: sonnet, the base's are unchanged, a case outside the tag too"
ab --base-model opus --candidate-model sonnet --fresh-base
expect_code 1
expect_eq "$(model_of base propose/a-in)" "model: opus"
expect_eq "$(model_of base apply/b-in)" "model: opus"
expect_eq "$(model_of base verify/c-out)" "model: sonnet"
expect_eq "$(model_of cand propose/a-in)" "model: sonnet"
expect_eq "$(model_of cand apply/b-in)" "model: sonnet"
expect_eq "$(model_of cand verify/c-out)" "model: sonnet"
expect_has "eval-ab.sh: cand — execution.model: sonnet in 2 case(s) of route-s"
expect_has "base master model=opus: quality=1"
expect_has "cand master model=sonnet: quality=1"
expect_eq "$(cat "$R/evals/propose/a-in/case.yaml")" "$ORIG_A"
expect_eq "$(cat "$R/evals/apply/b-in/case.yaml")" "$ORIG_B"
expect_eq "$(git -C "$R" status --porcelain)" ""
name="… the ab.tsv row names each side's model after its ref"
row=$(tail -n 1 "$R/evals/results/ab.tsv")
expect_eq "$(printf '%s\n' "$row" | cut -f2-4)" "$(printf 'route-s\tmaster model=opus\tmaster model=sonnet')"
expect_eq "$(printf '%s\n' "$row" | awk -F '\t' '{ print NF }')" 7

name="a case without a model line gets one inside its execution block"
ab --candidate-model haiku --keep
expect_code 1
kept=$(printf '%s\n' "$out" | sed -n 's/^worktrees kept in //p')
awk '/^execution:/ { e = 1; next } e && /^[^ ]/ { e = 0 } e && /^  model: haiku$/ { f = 1 } END { exit !f }' "$kept/cand/evals/apply/b-in/case.yaml" \
  && ok || bad "no model line in the execution block: $(cat "$kept/cand/evals/apply/b-in/case.yaml")"
grep -q '^graders:' "$kept/cand/evals/apply/b-in/case.yaml" && ok || bad "the graders were lost"
expect_eq "$(grep -c '^  model:' "$kept/cand/evals/apply/b-in/case.yaml")" 1
git -C "$R" worktree remove --force "$kept/base" 2>/dev/null; git -C "$R" worktree remove --force "$kept/cand" 2>/dev/null; rm -rf "$kept"

name="two base models → two cache keys; the same base model again → the cached baseline"
rm -f "$R/evals/results/base-cache.tsv"
ab --base-model opus --candidate-model sonnet
ab --base-model sonnet --candidate-model sonnet
expect_eq "$(wc -l < "$R/evals/results/base-cache.tsv" | tr -d ' ')" 2
expect_eq "$(cut -f1 "$R/evals/results/base-cache.tsv" | sed -n 's/.*:model=//p' | paste -sd, -)" "opus,sonnet"
ab --base-model opus --candidate-model sonnet
expect_has "cached baseline for route-s"
expect_eq "$(cat "$T/runs.log")" cand
name="… a run without the options keeps the key it had before E15 (no model part)"
ab
expect_code 1
expect_eq "$(tail -n 1 "$R/evals/results/base-cache.tsv" | cut -f1 | grep -c 'model=')" 0

name="the cache key holds the eval version without shasum on PATH, and a changed case makes a new baseline"
printf '#!/bin/bash\necho "shasum: command not found" >&2; exit 127\n' > "$T/bin/shasum"; chmod +x "$T/bin/shasum"
rm -f "$R/evals/results/base-cache.tsv"
ab
key=$(cut -f1 "$R/evals/results/base-cache.tsv")
printf '%s\n' "$key" | grep -Eq '^[0-9a-f]{40}:route-s:r2:[0-9a-f]{12}:bash:-$' && ok || bad "no eval version in the cache key: $key"
ab
expect_eq "$(cat "$T/runs.log")" cand
printf '# changed\n' >> "$R/evals/apply/b-in/case.yaml"
ab
expect_eq "$(paste -sd, - < "$T/runs.log")" base,cand
printf '%s\n' "$ORIG_B" > "$R/evals/apply/b-in/case.yaml"
rm -f "$T/bin/shasum"

name="a run without the options changes no case.yaml"
ab --fresh-base
expect_code 1
expect_eq "$(model_of base propose/a-in)" "model: sonnet"
expect_eq "$(model_of base apply/b-in)" ""
expect_eq "$(model_of cand propose/a-in)" "model: sonnet"
expect_eq "$(model_of cand apply/b-in)" ""
expect_eq "$(model_of cand verify/c-out)" "model: sonnet"
expect_has "base master: quality=1"
row=$(tail -n 1 "$R/evals/results/ab.tsv")
expect_eq "$(printf '%s\n' "$row" | cut -f3-4)" "$(printf 'master\tmaster')"

name="a usage limit in a run's error stops the A/B: exit 4, no candidate run, no cached baseline"
for text in "exit 1: You've hit your 5-hour limit · resets 5:20pm (Europe/Warsaw) · out of usage credits" \
  "exit 1: You've hit your weekly limit · resets Mon" "Claude AI usage limit reached"; do
  rm -f "$R/evals/results/base-cache.tsv"
  FAKE_LIMIT=base FAKE_LIMIT_TEXT=$text ab
  expect_code 4
  expect_has "usage limit reached during the base run"
  expect_eq "$(cat "$T/runs.log")" base
  [ ! -s "$R/evals/results/base-cache.tsv" ] && ok || bad "a baseline cut by a limit was cached"
done
name="… on the candidate side: exit 4, no ab.tsv row, the baseline stays cached for the rerun"
rm -f "$R/evals/results/ab.tsv"
FAKE_LIMIT=cand FAKE_LIMIT_TEXT="You've hit your 5-hour limit · resets 5:20pm" ab
expect_code 4
expect_has "the baseline is cached"
[ ! -e "$R/evals/results/ab.tsv" ] && ok || bad "a decision was recorded from a run cut by a limit"
ab
expect_code 1
expect_eq "$(cat "$T/runs.log")" cand
name="… another error is not a limit: exit 3"
FAKE_LIMIT=base FAKE_LIMIT_TEXT="exit 1: timed out after 2700 s" ab --fresh-base
expect_code 3

name="usage: a model with a space or a quote → exit 2; a tag without a case → exit 2"
ab --candidate-model "son net"
expect_code 2
ab --candidate-model "x'y"
expect_code 2
out=$(cd "$R" && env PATH="$T/bin:$PATH" bash scripts/eval-ab.sh master master no-such-tag --runs 2 --candidate-model sonnet --fresh-base 2>&1); code=$?
expect_code 2
expect_has "no case of tag no-such-tag"

echo "eval-ab.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
