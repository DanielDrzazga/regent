#!/usr/bin/env bash
# eval-score.sh — the eval oracle: runs a skill's eval set, computes one result line and decides
# keep/discard between a baseline and a candidate. The script counts, not the model (docs/evals.md).
#
# Usage:
#   eval-score.sh run <plugin-dir> <tag> <result.json> [options]       eval + result line
#       --runs N            runs per case (default: from case.yaml)
#       --budget USD        hard cost limit of the eval run (--max-cost-usd)
#       -j N                cases in parallel (default 2)
#       --files a,b         candidate files (paths relative to the plugin) — for the prompt= field
#       --no-bash           without Bash (--disallow-tools Bash): a machine without a sandbox (bwrap)
#   eval-score.sh score <result.json> [--plugin <dir>] [--files a,b] [--keep-traces]
#                                                                  result line from an existing JSON
#   eval-score.sh decide <best-line> <candidate-line> [--noise 0.05] [--tnoise <time threshold>]
#                                                  keep|discard: reason (exit 0 = keep, 1 = discard)
#
# Result line (key=value fields, one line):
#   quality  mean case score (eval run score 0..1, averaged over runs)
#   cost     sum of per-case median cost in USD (tokens weighted by pricing, subagents included)
#   tokens   sum of per-case median tokens (input + cache write and read + output, every model in
#            the trace's result.modelUsage); 0 when the trace is missing
#   models   the same per model family: opus:<tokens>,sonnet:<tokens>,… ("-" without traces)
#   seconds  sum of per-case median time
#   prompt   bytes of the candidate files (--files); 0 without --files
#   spread   relative cost spread of the set: Σ(max − min) / Σ case medians (≈ 2σ of the difference
#            of two measurements — a baseline run ×3 gives the noise threshold)
#   tspread  the same for time — time varies more than cost, so it has its own threshold (--tnoise)
#   cases    <case>:<score>,… (name without the prefix up to the first "-")
#   failed   <grader>:<failed>/<runs>,… or "-"
#   errors   runs that errored (timeout, crash) — 0 for a healthy eval
#
# The decide rule: quality gate — the candidate's quality ≥ the best one's, and every case at 1.00
# stays at 1.00. Then keep when: cost drops by more than --noise; or time drops by more than
# --tnoise while cost does not rise beyond --noise; or cost and time stay within their thresholds and
# the prompt is shorter. A candidate with errors > 0 → discard. --tnoise defaults to --noise.
#
# run creates the directory of <result.json> first; the eval log goes to <result.json>.log.
# run calls the eval with --keep-temp (traces for tokens=) and removes the sandbox dirs after scoring.
# Workspace graders (<case dir>/workspace.graders, docs/evals.md) run in run and score before that removal.
# Exit codes: 0 — ok (decide: keep), 1 — decide: discard, 2 — wrong usage, 3 — the eval failed.

set -u

usage() { sed -n '2,39p' "$0" | sed -E 's/^# ?//'; exit 2; }
die() { echo "eval-score.sh: $*" >&2; exit 2; }
command -v jq >/dev/null || die "jq not found (brew install jq / apt install jq)"

# Removes an eval sandbox named in the eval's JSON or log — only a real directory (not a symlink) whose
# resolved path lies under a temp root, and whose name is a sandbox's (claude-eval-* / e-*). The roots are
# ${TMPDIR:-/tmp} and /tmp: on macOS the eval keeps its sandboxes in /tmp (/private/tmp) although TMPDIR
# is /var/folders/…. Anything else is left alone: the path is text from a run's output.
TMP_ROOTS=$( { cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P; cd /tmp 2>/dev/null && pwd -P; } | awk 'NF && !seen[$0]++')
under_tmp_root() {
  while IFS= read -r r; do
    case "$1" in "$r"/*) return 0 ;; esac
  done <<EOF
$TMP_ROOTS
EOF
  return 1
}
rm_sandbox() {
  [ -n "$TMP_ROOTS" ] && [ -d "$1" ] && [ ! -L "$1" ] || return 0
  real=$(cd "$1" 2>/dev/null && pwd -P) || return 0
  under_tmp_root "$real" || return 0
  case "$real" in */claude-eval-*|*/e-*) ;; *) return 0 ;; esac
  chmod -R u+rwX "$real" 2>/dev/null; rm -rf "$real"
}

# Bytes of the candidate files, paths relative to the plugin, comma-separated.
prompt_bytes() {
  plugin=$1; files=$2; total=0
  [ -n "$files" ] || { echo 0; return; }
  old_ifs=$IFS; IFS=,
  for f in $files; do
    [ -f "$plugin/$f" ] || die "candidate file not found: $plugin/$f"
    n=$(wc -c < "$plugin/$f" | tr -d ' ')
    total=$((total + n))
  done
  IFS=$old_ifs
  echo "$total"
}

# Tokens of one run per model family from its trace (result.modelUsage includes subagents):
# a JSON object {"opus": n, "sonnet": n}; no trace → {}.
trace_tokens() {
  [ -f "$1" ] || { echo '{}'; return; }
  jq -sc '[.[] | select(.type == "result") | .modelUsage // {} | to_entries[]
          | {model: (.key | if test("opus") then "opus" elif test("sonnet") then "sonnet"
                            elif test("haiku") then "haiku" else . end),
             n: ((.value.inputTokens // 0) + (.value.outputTokens // 0)
                 + (.value.cacheReadInputTokens // 0) + (.value.cacheCreationInputTokens // 0))}]
          | group_by(.model) | map({key: .[0].model, value: (map(.n) | add)}) | from_entries' "$1"
}

# Workspace graders (docs/evals.md → Workspace graders): <case dir>/workspace.graders holds lines
# "<name>: <command>"; a grader passes when the command, run in the run's workspace, exits 0 with empty
# stdout. The eval engine does not know them — the scorer runs them before it removes the sandboxes.
WS_FILE=workspace.graders
US=$(printf '\037')

# The grader lines of a workspace.graders file as "<name>US<command>"; exit 1 on a malformed line.
ws_lines() {
  awk '/^[[:space:]]*(#|$)/ { next }
    { i = index($0, ":"); name = substr($0, 1, i - 1); cmd = substr($0, i + 1); sub(/^[[:space:]]+/, "", cmd)
      if (i < 2 || name !~ /^[A-Za-z0-9][A-Za-z0-9_-]*$/ || cmd == "") {
        printf "%s:%d: expected <name>: <command>\n", FILENAME, FNR > "/dev/stderr"; bad = 1; next }
      printf "%s\037%s\n", name, cmd }
    END { exit bad }' "$1"
}

# The case directory whose case.yaml has this name:, under <plugin>/evals.
case_dir() { # $1 plugin, $2 case name
  for f in "$1"/evals/*/*/case.yaml; do
    [ -f "$f" ] || continue
    n=$(sed -n 's/^name:[[:space:]]*//p' "$f" | head -1 | tr -d "\"' \r")
    [ "$n" = "$2" ] && { dirname "$f"; return; }
  done
}

# PATH without empty, relative or sandbox entries: the workspace never supplies a binary.
ws_path() { # $1 physical sandbox dir
  wp=""; old_ifs=$IFS; IFS=:
  for p in $PATH; do
    case "$p" in /*) ;; *) continue ;; esac
    case "$p/" in "$1"/*) continue ;; esac
    wp=${wp:+$wp:}$p
  done
  IFS=$old_ifs; echo "$wp"
}

# One workspace grader in one run's sandbox: exit 0 pass, 1 fail; the reason on stdout.
# The workspace (<sandbox>/home/cwd, sealed/home/cwd in a kept sandbox) was written by the plugin under
# test, so the command never runs when the workspace is missing or resolves outside the sandbox, and git
# reads a copy of .git with a clean config and no hooks — no fsmonitor, pager, filter or hook from the
# workspace runs — with no system or global config, an empty HOME and a sanitized PATH.
ws_check() { # $1 sandbox dir, $2 command
  ws_sb=$1; ws_cmd=$2
  [ -n "$ws_sb" ] && [ -d "$ws_sb" ] || { echo "refused: the run's sandbox is gone"; return 1; }
  ws_sbr=$(cd -P "$ws_sb" && pwd -P) || { echo "refused: the sandbox is unreadable"; return 1; }
  ws_dir=$ws_sb/home/cwd
  [ -d "$ws_dir" ] || [ -L "$ws_dir" ] || ws_dir=$ws_sb/sealed/home/cwd
  [ -d "$ws_dir" ] && [ ! -L "$ws_dir" ] || { echo "refused: no workspace at $ws_sb/home/cwd"; return 1; }
  ws_real=$(cd -P "$ws_dir" && pwd -P) || { echo "refused: the workspace is unreadable"; return 1; }
  case "$ws_real/" in "$ws_sbr"/*) ;; *) echo "refused: the workspace resolves outside the sandbox"; return 1 ;; esac
  ws_tmp=$(mktemp -d "${TMPDIR:-/tmp}/eval-ws.XXXXXX")
  mkdir "$ws_tmp/home"
  set -- GIT_CEILING_DIRECTORIES="$(dirname "$ws_real")"
  if [ -e "$ws_real/.git" ] || [ -L "$ws_real/.git" ]; then
    if [ -L "$ws_real/.git" ] || [ ! -d "$ws_real/.git" ]; then
      rm -rf "$ws_tmp"; echo "refused: .git in the workspace is not a directory"; return 1
    fi
    cp -R "$ws_real/.git" "$ws_tmp/git" 2>/dev/null || { rm -rf "$ws_tmp"; echo "refused: .git unreadable"; return 1; }
    rm -rf "$ws_tmp/git/hooks" "$ws_tmp/git/config.worktree"
    fmt=$(env -i GIT_CONFIG_NOSYSTEM=1 HOME="$ws_tmp/home" git config --no-includes -f "$ws_tmp/git/config" \
      --get extensions.objectformat 2>/dev/null)
    if [ -n "$fmt" ]; then
      printf '[core]\n\trepositoryformatversion = 1\n\tbare = false\n[extensions]\n\tobjectformat = %s\n' "$fmt"
    else
      printf '[core]\n\trepositoryformatversion = 0\n\tbare = false\n'
    fi > "$ws_tmp/git/config"
    set -- "$@" GIT_DIR="$ws_tmp/git" GIT_WORK_TREE="$ws_real"
  fi
  # Config from the environment outranks any repo config, submodules included.
  ws_out=$(cd "$ws_real" && env -i PATH="$(ws_path "$ws_sbr")" HOME="$ws_tmp/home" LC_ALL=C \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 GIT_PAGER=cat PAGER=cat \
    GIT_CONFIG_COUNT=4 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false \
    GIT_CONFIG_KEY_1=core.hooksPath GIT_CONFIG_VALUE_1=/dev/null \
    GIT_CONFIG_KEY_2=diff.ignoreSubmodules GIT_CONFIG_VALUE_2=all \
    GIT_CONFIG_KEY_3=protocol.allow GIT_CONFIG_VALUE_3=never \
    "$@" /bin/sh -c "$ws_cmd" < /dev/null 2>/dev/null)
  ws_rc=$?
  rm -rf "$ws_tmp"
  [ "$ws_rc" -eq 0 ] || { echo "exit $ws_rc"; return 1; }
  [ -z "$ws_out" ] || { echo "stdout: $(printf '%s' "$ws_out" | head -1)"; return 1; }
  return 0
}

# The eval JSON with every workspace grader's result appended to its run's graders and the run's score
# recomputed (the mean of the scored graders' weights), into $2. A run that errored fails them unrun.
ws_grade() { # $1 json, $2 out json, $3 plugin, $4 keep sealed sandboxes sealed (1)
  for f in "$3"/evals/*/*/"$WS_FILE"; do
    [ -f "$f" ] || continue
    ws_lines "$f" > /dev/null || die "malformed $f"
  done
  res=$2.ws
  : > "$res"
  jq -r '.cases | to_entries[] | .key as $c | .value.name as $n | (.value.arms.with // []) | to_entries[]
    | [$c, .key, $n, (.value.tracePath // ""), (if (.value.error // "") != "" then 1 else 0 end)]
    | map(tostring) | join("\u001f")' "$1" | while IFS=$US read -r c r n t e; do
    cdir=$(case_dir "$3" "$n")
    [ -n "$cdir" ] && [ -f "$cdir/$WS_FILE" ] || continue
    sb=""; case "$t" in */out/trace.jsonl) sb=${t%/out/trace.jsonl} ;; esac
    sealed=0
    if [ -n "$sb" ] && [ -d "$sb/sealed" ] && [ ! -x "$sb/sealed" ]; then chmod u+rx "$sb/sealed" 2>/dev/null && sealed=1; fi
    ws_lines "$cdir/$WS_FILE" | while IFS=$US read -r g cmd; do
      if [ "$e" = 1 ]; then why="the run errored"; passed=false
      elif why=$(ws_check "$sb" "$cmd"); then passed=true
      else passed=false; fi
      [ "$passed" = true ] || echo "eval-score.sh: $n run $((r + 1)) $g failed — $why" >&2
      jq -nc --argjson c "$c" --argjson r "$r" --arg g "$g" --argjson p "$passed" --arg why "$why" \
        '{c: $c, r: $r, name: $g, passed: $p, why: $why}' >> "$res"
    done
    [ "$sealed" = 1 ] && [ "$4" = 1 ] && chmod 000 "$sb/sealed"
  done
  jq --slurpfile ws "$res" '
    reduce $ws[] as $g (.; .cases[$g.c].arms.with[$g.r] |= (
      (.graders // []) as $old
      | ([$old[] | select(.scored != false) | .weight // 1] | add // 0) as $w
      | .score = (((.score // 0) * $w + (if $g.passed then 1 else 0 end)) / ($w + 1))
      | .graders = $old + [{name: $g.name, passed: $g.passed, scored: true, weight: 1,
                            explanation: (if $g.passed then "workspace command clean" else $g.why end)}]))' "$1" > "$2"
  rm -f "$res"
}

score() {
  json=$1; plugin=$2; files=$3; keep_traces=$4
  [ -f "$json" ] || die "eval result not found: $json"
  wjson=""
  if ls "$plugin"/evals/*/*/"$WS_FILE" > /dev/null 2>&1; then
    wjson=$(mktemp "${TMPDIR:-/tmp}/eval-score-ws.XXXXXX")
    ws_grade "$json" "$wjson" "$plugin" "$keep_traces"
    json=$wjson
  fi
  # Per-run tokens are added before the medians are computed (jq does not read files).
  toks=$(jq -r '.cases[] | .arms.with[]? | .tracePath // ""' "$json" | while IFS= read -r t; do
    trace_tokens "$t"
  done | jq -sc '.')
  prompt=$(prompt_bytes "$plugin" "$files")
  jq -r --argjson toks "$toks" --arg prompt "$prompt" '
    def median: sort | if length == 0 then 0
      elif length % 2 == 1 then .[length / 2 | floor]
      else (.[length / 2 - 1] + .[length / 2]) / 2 end;
    def r2: . * 100 | round / 100;
    def r3: . * 1000 | round / 1000;
    def short: sub("^[^-]*-"; "");
    # Assign tokens to every run in file order.
    [.cases[] | {name, runs: [.arms.with[]?]}] as $cs
    | ([$cs[] | .runs | length] | add // 0) as $nruns
    | (reduce range(0; $cs | length) as $i ({off: 0, out: []};
        ($cs[$i].runs | length) as $n
        | .out += [$cs[$i] + {toks: $toks[.off:(.off + $n)]}] | .off += $n)).out as $cases
    | [$cases[] | (.toks | map(keys[]) | unique) as $models | {
        name: (.name | short),
        score: ([.runs[].score // 0] | if length == 0 then 0 else add / length end),
        cost: ([.runs[].costUsd // 0] | median),
        secs: ([.runs[].durationSeconds // 0] | median),
        toks: ([.toks[] | [.[]] | add // 0] | median),
        models: (. as $c | [$models[] as $m | {key: $m, value: ([$c.toks[] | .[$m] // 0] | median)}] | from_entries),
        range: ([.runs[].costUsd // 0] | if length < 2 then 0 else max - min end),
        trange: ([.runs[].durationSeconds // 0] | if length < 2 then 0 else max - min end),
        errors: ([.runs[] | select((.error // "") != "")] | length),
        failed: [.runs[].graders[]? | select(.passed == false and .scored != false) | .name]
      }] as $rows
    | ($rows | length) as $n
    | [$rows[].failed[]] as $f
    | ([$f | group_by(.)[] | "\(.[0]):\(length)/\($nruns)"] | join(",")) as $failed
    | ([$rows[].models | to_entries[]] | group_by(.key)
        | map("\(.[0].key):\(map(.value) | add | floor)") | join(",")) as $models
    | "quality=\(if $n == 0 then 0 else ([$rows[].score] | add / $n | r3) end)"
      + " cost=\([$rows[].cost] | add // 0 | r3)"
      + " tokens=\([$rows[].toks] | add // 0 | floor)"
      + " models=\(if $models == "" then "-" else $models end)"
      + " seconds=\([$rows[].secs] | add // 0 | floor)"
      + " prompt=\($prompt)"
      + " spread=\(([$rows[].cost] | add // 0) as $c | if $c == 0 then 0 else ([$rows[].range] | add) / $c | r2 end)"
      + " tspread=\(([$rows[].secs] | add // 0) as $s | if $s == 0 then 0 else ([$rows[].trange] | add) / $s | r2 end)"
      + " cases=\([$rows[] | "\(.name):\(.score | r2)"] | join(","))"
      + " failed=\(if $failed == "" then "-" else $failed end)"
      + " errors=\([$rows[].errors] | add // 0)"
  ' "$json"
  if [ "$keep_traces" != 1 ]; then
    jq -r '.cases[] | .arms.with[]? | .tracePath // ""' "$json" | while IFS= read -r t; do
      case "$t" in */out/trace.jsonl) d=${t%/out/trace.jsonl} ;; *) continue ;; esac
      rm_sandbox "$d"
    done
  fi
  [ -z "$wjson" ] || rm -f "$wjson"
}

# A field's value from a result line.
field() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -1; }

decide() {
  best=$1; cand=$2; noise=$3; tnoise=$4
  [ "$(field "$cand" errors)" = 0 ] || { echo "discard: runs with errors (errors=$(field "$cand" errors))"; return 1; }
  BQ=$(field "$best" quality) CQ=$(field "$cand" quality) \
  BK=$(field "$best" cost) CK=$(field "$cand" cost) \
  BT=$(field "$best" seconds) CT=$(field "$cand" seconds) \
  BP=$(field "$best" prompt) CP=$(field "$cand" prompt) \
  BC=$(field "$best" cases) CC=$(field "$cand" cases) NOISE=$noise TNOISE=$tnoise \
  awk 'BEGIN {
    if (ENVIRON["CQ"] + 0 < ENVIRON["BQ"] - 0.0005) { printf "discard: quality %s < %s\n", ENVIRON["CQ"], ENVIRON["BQ"]; exit 1 }
    nb = split(ENVIRON["BC"], b, ","); nc = split(ENVIRON["CC"], c, ",")
    for (i = 1; i <= nc; i++) { split(c[i], kv, ":"); cs[kv[1]] = kv[2] }
    for (i = 1; i <= nb; i++) {
      split(b[i], kv, ":")
      if (kv[2] + 0 >= 1 && (!(kv[1] in cs) || cs[kv[1]] + 0 < 1)) {
        printf "discard: case %s dropped from 1.00 to %s\n", kv[1], (kv[1] in cs ? cs[kv[1]] : "missing"); exit 1
      }
    }
    n = ENVIRON["NOISE"] + 0; tn = ENVIRON["TNOISE"] + 0; bk = ENVIRON["BK"] + 0; ck = ENVIRON["CK"] + 0; bt = ENVIRON["BT"] + 0; ct = ENVIRON["CT"] + 0
    dk = (bk > 0) ? (ck - bk) / bk : 0
    dt = (bt > 0) ? (ct - bt) / bt : 0
    if (dk < -n) { printf "keep: cost %+.0f%% (%.3f → %.3f USD)\n", dk * 100, bk, ck; exit 0 }
    if (dt < -tn && dk <= n) { printf "keep: time %+.0f%% (%d → %d s), cost %+.0f%%\n", dt * 100, bt, ct, dk * 100; exit 0 }
    if (dk <= n && dk >= -n && dt <= tn && dt >= -tn && ENVIRON["CP"] + 0 < ENVIRON["BP"] + 0) {
      printf "keep: simpler prompt (%d → %d B), cost %+.0f%%, time %+.0f%%\n", ENVIRON["BP"], ENVIRON["CP"], dk * 100, dt * 100; exit 0
    }
    printf "discard: cost %+.0f%% (threshold %.0f%%), time %+.0f%% (threshold %.0f%%), prompt %d → %d B\n", dk * 100, n * 100, dt * 100, tn * 100, ENVIRON["BP"], ENVIRON["CP"]
    exit 1
  }'
}

cmd=${1:-}
[ -n "$cmd" ] || usage
shift
case "$cmd" in
  -h|--help) usage ;;
  run)
    [ $# -ge 3 ] || usage
    plugin=$1; tag=$2; out=$3; shift 3
    runs=""; budget=""; jobs=2; files=""; tools="Bash Write Edit"; nobash=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --runs) runs=$2; shift 2 ;;
        --budget) budget=$2; shift 2 ;;
        -j) jobs=$2; shift 2 ;;
        --files) files=$2; shift 2 ;;
        --no-bash) tools="Write Edit"; nobash=1; shift ;;
        *) die "unknown option: $1" ;;
      esac
    done
    [ -d "$plugin/evals" ] || die "$plugin/evals not found"
    mkdir -p "$(dirname "$out")" || die "cannot create the directory of $out"
    set -- plugin eval "$plugin" --eval-dir evals --tag "$tag" --ablation none --scaffold \
      --trust-plugin --allow-tools $tools --no-publish --keep-temp --json "$out" -j "$jobs" \
      --threshold 0
    [ "$nobash" = 1 ] && set -- "$@" --disallow-tools Bash
    [ -n "$runs" ] && set -- "$@" --runs "$runs"
    [ -n "$budget" ] && set -- "$@" --max-cost-usd "$budget"
    # EVAL_CLEAN_HOME=1 — the eval runs with an empty HOME, so its Bash sandbox does not see a ~/.docker
    # that Docker Desktop keeps filling with symlinks (the sandbox refuses those). A clean HOME has no
    # login: pass a token from `claude setup-token` in CLAUDE_CODE_OAUTH_TOKEN (it uses your plan).
    if [ "${EVAL_CLEAN_HOME:-}" = 1 ]; then
      [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] || die "EVAL_CLEAN_HOME=1 needs CLAUDE_CODE_OAUTH_TOKEN (claude setup-token) — docs/evals.md"
      ehome=$(mktemp -d "${TMPDIR:-/tmp}/eval-home.XXXXXX")
      # Skills commit during the eval (apply, bugfix): an identity, as the test project's own commits have.
      printf '[user]\n\tname = Regent Eval\n\temail = eval@example.invalid\n' > "$ehome/.gitconfig"
      HOME=$ehome claude "$@" > "$out.log" 2>&1
      rc=$?
      chmod -R u+rwX "$ehome" 2>/dev/null; rm -rf "$ehome"
    else
      claude "$@" > "$out.log" 2>&1
      rc=$?
    fi
    # 0 — ok, 1 — threshold (disabled by --threshold 0), 2 — cost limit (partial result).
    if [ ! -f "$out" ]; then echo "eval-score.sh: the eval failed (exit $rc), log: $out.log" >&2; exit 3; fi
    # EVAL_KEEP_TRACES=1 keeps the run sandboxes (traces, the test project as the skill left it).
    keep_runs=0; [ "${EVAL_KEEP_TRACES:-}" = 1 ] && keep_runs=1
    score "$out" "$plugin" "$files" "$keep_runs"
    # After scoring: the eval also keeps sealed sandboxes of runs without a trace — remove those too.
    [ "$keep_runs" = 1 ] || sed -n 's/^.*kept \(\/[^:]*\/e-[A-Za-z0-9]*\):.*$/\1/p' "$out.log" | while IFS= read -r d; do
      rm_sandbox "$d"
    done
    first=$(jq -r '[.cases[] | .arms.with[]? | .error // empty] | first // empty' "$out")
    [ -z "$first" ] || echo "eval-score.sh: a run errored — $first" >&2
    ;;
  score)
    [ $# -ge 1 ] || usage
    json=$1; shift; plugin=.; files=""; keep=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --plugin) plugin=$2; shift 2 ;;
        --files) files=$2; shift 2 ;;
        --keep-traces) keep=1; shift ;;
        *) die "unknown option: $1" ;;
      esac
    done
    score "$json" "$plugin" "$files" "$keep"
    ;;
  decide)
    [ $# -ge 2 ] || usage
    best=$1; cand=$2; shift 2; noise=0.05; tnoise=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --noise) noise=$2; shift 2 ;;
        --tnoise) tnoise=$2; shift 2 ;;
        *) die "unknown option: $1" ;;
      esac
    done
    decide "$best" "$cand" "$noise" "${tnoise:-$noise}"
    ;;
  *) usage ;;
esac
