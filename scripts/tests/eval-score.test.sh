#!/usr/bin/env bash
# Tests of scripts/eval-score.sh — the result line from `claude plugin eval` JSON (medians, tokens from
# traces, per-model tokens, failed graders, spread) and the keep/discard rule. No model: synthetic JSON
# and traces.
# Usage: bash scripts/tests/eval-score.test.sh      (exit 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
SCRIPT="$(cd "$(dirname "$0")" && pwd)/../eval-score.sh"
if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP eval-score.sh: jq not found"
  exit 0
fi
T=$(mktemp -d "${TMPDIR:-/tmp}/eval-score.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "out: $out" | sed 's/^/    /'; }

# A run's trace: a result record with modelUsage of two models (main session and subagent).
trace() { # $1 dir, $2 tokens per model
  mkdir -p "$1/out"
  printf '{"type":"system","subtype":"init"}\n{"type":"result","modelUsage":{"claude-opus-test":{"inputTokens":%s,"outputTokens":0,"cacheReadInputTokens":0,"cacheCreationInputTokens":0},"claude-sonnet-test":{"inputTokens":%s,"outputTokens":0,"cacheReadInputTokens":0,"cacheCreationInputTokens":0}}}\n' "$2" "$2" \
    > "$1/out/trace.jsonl"
}
trace "$T/claude-eval-a1" 100
trace "$T/claude-eval-a2" 300
trace "$T/claude-eval-b1" 50
mkdir -p "$T/plugin/skills/apply"
printf '0123456789' > "$T/plugin/skills/apply/SKILL.md"

cat > "$T/eval.json" <<EOF
{"cases":[
 {"name":"apply-train-one","arms":{"with":[
   {"score":1,"costUsd":1.0,"durationSeconds":100,"tracePath":"$T/claude-eval-a1/out/trace.jsonl",
    "graders":[{"name":"g1","passed":true},{"name":"g2","passed":true}]},
   {"score":0.5,"costUsd":3.0,"durationSeconds":300,"tracePath":"$T/claude-eval-a2/out/trace.jsonl",
    "graders":[{"name":"g1","passed":true},{"name":"g2","passed":false}]}]}},
 {"name":"apply-train-two","arms":{"with":[
   {"score":1,"costUsd":0.5,"durationSeconds":40,"tracePath":"$T/claude-eval-b1/out/trace.jsonl",
    "graders":[{"name":"g3","passed":true},{"name":"ind","passed":false,"scored":false}]}]}}
]}
EOF

name="score: medians, tokens from traces, per-model tokens, failed graders, prompt from --files"
out=$(bash "$SCRIPT" score "$T/eval.json" --plugin "$T/plugin" --files skills/apply/SKILL.md --keep-traces)
want="quality=0.875 cost=2.5 tokens=500 models=opus:250,sonnet:250 seconds=240 prompt=10 spread=0.8 tspread=0.83 cases=train-one:0.75,train-two:1 failed=g2:1/3 errors=0"
if [ "$out" = "$want" ]; then ok; else ko "line"; echo "    want: $want"; fi
if [ -d "$T/claude-eval-a1" ]; then ok; else ko "--keep-traces removed the traces"; fi

name="score without --keep-traces removes the eval sandboxes"
out=$(bash "$SCRIPT" score "$T/eval.json" --plugin "$T/plugin")
case "$out" in *"tokens=500 "*) ok ;; *) ko "tokens counted before removal" ;; esac
if [ ! -d "$T/claude-eval-a1" ] && [ ! -d "$T/claude-eval-b1" ]; then ok; else ko "sandboxes left behind"; fi
out=$(bash "$SCRIPT" score "$T/eval.json" --plugin "$T/plugin")
case "$out" in *"tokens=0 models=- "*) ok ;; *) ko "without traces tokens=0 models=-" ;; esac

# The script accepts sandboxes under ${TMPDIR:-/tmp} and /tmp. Look-alike directories outside both go to K
# under /var/tmp (neither root on macOS or Linux); where /var/tmp is missing or resolves under a root,
# the "kept outside" checks are skipped.
K=$(mktemp -d /var/tmp/eval-score-out.XXXXXX 2>/dev/null) || K=""
if [ -n "$K" ]; then
  kr=$(cd "$K" && pwd -P); sr=$(cd /tmp && pwd -P)
  case "$kr/" in "$sr"/*|"$(cd "$T" && pwd -P)"/*) rm -rf "$K"; K="" ;; esac
fi
trap 'rm -rf "$T"; [ -z "$K" ] || rm -rf "$K"' EXIT
outside() { # $1 = check passed (0/1), $2 = failure message
  if [ -z "$K" ]; then ok; elif [ "$1" = 1 ]; then ok; else ko "$2"; fi
}

name="score removes only sandboxes that resolve under a temp root"
# TMPDIR of the run = $T/tmp: a sandbox there goes; look-alike paths outside the roots (directly, through
# "..", through a symlink) stay
mkdir -p "$T/tmp"
trace "$T/tmp/claude-eval-in" 10
up=$(printf '%s' "$T/tmp" | tr -cd / | sed 's#/#/..#g')
if [ -n "$K" ]; then
  trace "$K/e-victim" 10
  trace "$K/claude-eval-victim2" 10
  mkdir -p "$K/e-linked/out"
  ln -s "$K/e-linked" "$T/tmp/e-link"
fi
cat > "$T/scope.json" <<EOF
{"cases":[{"name":"x-scope","arms":{"with":[
  {"score":1,"costUsd":1,"durationSeconds":1,"tracePath":"$T/tmp/claude-eval-in/out/trace.jsonl","graders":[]},
  {"score":1,"costUsd":1,"durationSeconds":1,"tracePath":"$K/e-victim/out/trace.jsonl","graders":[]},
  {"score":1,"costUsd":1,"durationSeconds":1,"tracePath":"$T/tmp$up$K/claude-eval-victim2/out/trace.jsonl","graders":[]},
  {"score":1,"costUsd":1,"durationSeconds":1,"tracePath":"$T/tmp/e-link/out/trace.jsonl","graders":[]}]}}]}
EOF
out=$(TMPDIR="$T/tmp" bash "$SCRIPT" score "$T/scope.json" 2>&1)
if [ ! -d "$T/tmp/claude-eval-in" ]; then ok; else ko "a sandbox under the temp directory left behind"; fi
outside "$([ -f "$K/e-victim/out/trace.jsonl" ] && echo 1)" "removed a directory outside the temp roots"
outside "$([ -f "$K/claude-eval-victim2/out/trace.jsonl" ] && echo 1)" "removed a directory reached through .."
outside "$([ -d "$K/e-linked/out" ] && echo 1)" "removed a symlink's target"

name="score removes a sandbox under /tmp while TMPDIR points elsewhere (the eval's sandboxes on macOS)"
sys=$(mktemp -d /tmp/e-XXXXXX)
trace "$sys" 10
[ -z "$K" ] || trace "$K/e-other" 10
cat > "$T/systmp.json" <<EOF
{"cases":[{"name":"x-sys","arms":{"with":[
  {"score":1,"costUsd":1,"durationSeconds":1,"tracePath":"$sys/out/trace.jsonl","graders":[]},
  {"score":1,"costUsd":1,"durationSeconds":1,"tracePath":"$K/e-other/out/trace.jsonl","graders":[]}]}}]}
EOF
out=$(TMPDIR="$T/tmp" bash "$SCRIPT" score "$T/systmp.json" 2>&1)
if [ ! -d "$sys" ]; then ok; else ko "a sandbox under /tmp left behind"; rm -rf "$sys"; fi
outside "$([ -f "$K/e-other/out/trace.jsonl" ] && echo 1)" "removed an e-* directory outside both temp roots"

name="score: an errored run counts in errors"
printf '{"cases":[{"name":"x-c","arms":{"with":[{"score":0,"costUsd":0,"durationSeconds":1,"error":"timed out","graders":[]}]}}]}' > "$T/err.json"
out=$(bash "$SCRIPT" score "$T/err.json")
case "$out" in *"errors=1"*) ok ;; *) ko "errors" ;; esac

# Workspace graders: <case dir>/workspace.graders, run by the scorer in each run's workspace
# (<sandbox>/home/cwd, or sealed/home/cwd in a kept sandbox).
# The fixture repos ignore the developer's own git config (a global excludes file may ignore ai/).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
G="git -c user.name=t -c user.email=t@example.invalid"
repo() { # $1 dir — a git repo with ai/ committed
  mkdir -p "$1/ai/changes/x"
  echo spec > "$1/ai/changes/x/tasks.md"
  (cd "$1" && git init -q . && git add ai && $G commit -qm init)
}
mkdir -p "$T/wsplugin/evals/apply/train-ws"
printf 'schema_version: "1.0"\nname: apply-train-ws\n' > "$T/wsplugin/evals/apply/train-ws/case.yaml"
printf '# comment\n\nai-committed: git status --porcelain -- ai/\n' > "$T/wsplugin/evals/apply/train-ws/workspace.graders"
wsjson() { # $1 sandbox dir — one run of apply-train-ws with one passed engine grader
  printf '{"cases":[{"name":"apply-train-ws","arms":{"with":[{"score":1,"costUsd":1,"durationSeconds":1,"tracePath":"%s/out/trace.jsonl","graders":[{"name":"g1","passed":true}]}]}}]}' "$1" > "$T/ws.json"
}
wsscore() { out=$(cd "$T/runner" && bash "$SCRIPT" score "$T/ws.json" --plugin "$T/wsplugin" --keep-traces 2>/dev/null); }
mkdir -p "$T/runner"

name="workspace grader: a clean ai/ → pass"
repo "$T/e-clean/home/cwd"; mkdir -p "$T/e-clean/out"; wsjson "$T/e-clean"; wsscore
case "$out" in *"quality=1 "*"failed=- "*) ok ;; *) ko "clean workspace should pass" ;; esac

name="workspace grader: an untracked file under ai/ → fail"
repo "$T/e-dirty/home/cwd"; mkdir -p "$T/e-dirty/out"; echo x > "$T/e-dirty/home/cwd/ai/changes/x/notes.md"
wsjson "$T/e-dirty"; wsscore
case "$out" in *"quality=0.5 "*"failed=ai-committed:1/1 "*) ok ;; *) ko "untracked ai/ file should fail" ;; esac

name="workspace grader: a missing workspace → fail, the command never runs"
printf 'ran: touch ran-here\n' > "$T/wsplugin/evals/apply/train-ws/workspace.graders"
wsjson "$T/e-gone"; wsscore
case "$out" in *"failed=ran:1/1 "*) ok ;; *) ko "missing workspace should fail" ;; esac
if [ -z "$(find "$T" -name ran-here)" ]; then ok; else ko "the command ran outside a workspace"; fi

name="workspace grader: a workspace that resolves outside the sandbox → refused"
repo "$T/outside"; mkdir -p "$T/e-link/home" "$T/e-link/out"; ln -s "$T/outside" "$T/e-link/home/cwd"
wsjson "$T/e-link"; wsscore
case "$out" in *"failed=ran:1/1 "*) ok ;; *) ko "symlinked workspace should be refused" ;; esac
if [ ! -e "$T/outside/ran-here" ]; then ok; else ko "the command ran outside the sandbox"; fi
printf 'ai-committed: git status --porcelain -- ai/\n' > "$T/wsplugin/evals/apply/train-ws/workspace.graders"

name="workspace grader: a sealed kept sandbox is read and sealed again"
repo "$T/e-seal/sealed/home/cwd"; mkdir -p "$T/e-seal/out"; chmod 000 "$T/e-seal/sealed"
wsjson "$T/e-seal"; wsscore
case "$out" in *"failed=- "*) ok ;; *) ko "sealed workspace should pass" ;; esac
# the mode bits, not an access probe: root may enter a mode-000 directory, so [ -x ] proves nothing there
perm() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
if [ "$(perm "$T/e-seal/sealed")" = 0 ]; then ok; else ko "sealed/ left open: mode $(perm "$T/e-seal/sealed")"; fi
chmod 700 "$T/e-seal/sealed"

name="workspace grader: git config and hooks written in the workspace never execute"
repo "$T/e-evil/home/cwd"; mkdir -p "$T/e-evil/out"
printf '#!/bin/sh\ntouch "%s/pwned"\n' "$T" > "$T/evil.sh"; chmod +x "$T/evil.sh"
(cd "$T/e-evil/home/cwd" && git config core.fsmonitor "$T/evil.sh" && git config core.pager "$T/evil.sh" \
  && cp "$T/evil.sh" .git/hooks/post-index-change && touch ai/changes/x/tasks.md)
wsjson "$T/e-evil"; wsscore
if [ ! -e "$T/pwned" ]; then ok; else ko "workspace git config or hook executed"; fi
case "$out" in *"failed=- "*) ok ;; *) ko "the hostile but clean workspace should still pass" ;; esac

name="workspace grader: a malformed workspace.graders line → exit 2"
printf 'no command here\n' > "$T/wsplugin/evals/apply/train-ws/workspace.graders"
out=$(bash "$SCRIPT" score "$T/ws.json" --plugin "$T/wsplugin" --keep-traces 2>&1); code=$?
if [ "$code" -eq 2 ]; then ok; else ko "exit $code"; fi

B="quality=0.9 cost=4.0 tokens=1000 seconds=600 prompt=1000 spread=0.05 cases=a:1,b:0.8 failed=- errors=0"
dec() { out=$(bash "$SCRIPT" decide "$B" "$1" --noise 0.05); code=$?; }

name="decide: cost lower beyond the threshold → keep"
dec "quality=0.9 cost=3.0 tokens=800 seconds=650 prompt=1000 spread=0 cases=a:1,b:0.8 failed=- errors=0"
if [ "$code" -eq 0 ] && printf '%s' "$out" | grep -q '^keep: cost -25%'; then ok; else ko "exit $code"; fi

name="decide: time lower, cost within the threshold → keep"
dec "quality=0.9 cost=4.1 tokens=1000 seconds=400 prompt=1000 spread=0 cases=a:1,b:0.8 failed=- errors=0"
if [ "$code" -eq 0 ] && printf '%s' "$out" | grep -q '^keep: time'; then ok; else ko "exit $code"; fi

name="decide: cost and time within noise, shorter prompt → keep (simplicity)"
dec "quality=0.9 cost=4.05 tokens=1000 seconds=590 prompt=900 spread=0 cases=a:1,b:0.8 failed=- errors=0"
if [ "$code" -eq 0 ] && printf '%s' "$out" | grep -q '^keep: simpler prompt'; then ok; else ko "exit $code"; fi

name="decide: time +15% within its own --tnoise 0.2, shorter prompt → keep"
out=$(bash "$SCRIPT" decide "$B" "quality=0.9 cost=4.05 tokens=1000 seconds=690 prompt=900 spread=0 cases=a:1,b:0.8 failed=- errors=0" --noise 0.05 --tnoise 0.2); code=$?
if [ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^keep: simpler prompt"; then ok; else ko "exit $code"; fi

name="decide: time +15% without --tnoise (threshold = --noise) → discard"
dec "quality=0.9 cost=4.05 tokens=1000 seconds=690 prompt=900 spread=0 cases=a:1,b:0.8 failed=- errors=0"
if [ "$code" -eq 1 ]; then ok; else ko "exit $code"; fi

name="decide: cost and time within noise, same prompt → discard"
dec "quality=0.9 cost=3.9 tokens=1000 seconds=590 prompt=1000 spread=0 cases=a:1,b:0.8 failed=- errors=0"
if [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q '^discard: cost'; then ok; else ko "exit $code"; fi

name="decide: lower quality → discard even when cheaper"
dec "quality=0.85 cost=1.0 tokens=100 seconds=100 prompt=10 spread=0 cases=a:1,b:0.7 failed=- errors=0"
if [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q '^discard: quality'; then ok; else ko "exit $code"; fi

name="decide: a case drops from 1.00 → discard despite a higher mean"
dec "quality=0.95 cost=1.0 tokens=100 seconds=100 prompt=10 spread=0 cases=a:0.9,b:1 failed=- errors=0"
if [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q '^discard: case a'; then ok; else ko "exit $code"; fi

name="decide: errors > 0 → discard"
dec "quality=1 cost=1.0 tokens=100 seconds=100 prompt=10 spread=0 cases=a:1,b:1 failed=- errors=1"
if [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q '^discard: runs with errors'; then ok; else ko "exit $code"; fi

name="run: the result's directory is created first (a fresh clone has no evals/results/)"
mkdir -p "$T/fakebin" "$T/runplugin/evals"
cat > "$T/fakebin/claude" <<'EOF'
#!/bin/sh
# fake `claude plugin eval`: a minimal eval JSON at the path after --json
while [ $# -gt 0 ]; do
  if [ "$1" = --json ]; then
    printf '{"cases":[{"name":"x-case","arms":{"with":[{"score":1,"costUsd":0.1,"durationSeconds":5,"graders":[]}]}}]}\n' > "$2"
    exit 0
  fi
  shift
done
exit 1
EOF
chmod +x "$T/fakebin/claude"
out=$(PATH="$T/fakebin:$PATH" bash "$SCRIPT" run "$T/runplugin" tag "$T/new/dir/r.json" 2>&1); code=$?
if [ "$code" -eq 0 ]; then ok; else ko "exit $code"; fi
case "$out" in "quality=1 cost=0.1 "*) ok ;; *) ko "result line" ;; esac
if [ -f "$T/new/dir/r.json.log" ]; then ok; else ko "no r.json.log"; fi

name="wrong usage → exit 2"
out=$(bash "$SCRIPT" unknown 2>&1); code=$?
if [ "$code" -eq 2 ]; then ok; else ko "exit $code"; fi

echo "eval-score.sh tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
