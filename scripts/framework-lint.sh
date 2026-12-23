#!/usr/bin/env bash
# framework-lint.sh — consistency of the Regent plugin: frontmatter, references, tables, regressions.
#
# The plugin is prompts, so the "test" is consistency: every reference to a skill, agent,
# template or script leads to an existing file, the tables in context/sdd-map.md and README.md
# match skills/ and agents/, the stage table of /regent:status matches the board page and its docs,
# the subagent budget of context/sdd.md matches the board page, and fixed prompt bugs do not come back.
# Finally it checks script syntax and runs the script tests in /bin/bash (3.2) and in bash from PATH,
# and the Node tests of the board page's logic (scripts/tests/*.test.js) when Node 18+ is installed —
# Node is a dev-only dependency of this gate; without it they are skipped with a SKIP line.
#
# Usage (in the regent repo):  bash scripts/framework-lint.sh
# Exit code: 0 = no ERROR, 1 = ERRORs found.

set -u
cd "$(dirname "$0")/.." || exit 2

errors=0
warnings=0
err()  { echo "ERROR $*"; errors=$((errors + 1)); }
warn() { echo "WARN  $*"; warnings=$((warnings + 1)); }

# File lists hold one path per line: `git ls-files -z` keeps names with spaces and non-ASCII characters
# unquoted, and files0 hands a list to xargs -0, so no file is split or silently skipped.
ls_files() { git ls-files -z --cached --others --exclude-standard -- "$@" 2>/dev/null | tr '\0' '\n'; }
files0() { printf '%s\n' "$1" | while IFS= read -r f; do [ -f "$f" ] && printf '%s\0' "$f"; done; }
# grep over the files of a newline-separated list: in_files "$LIST" <grep args>
in_files() { l=$1; shift; files0 "$l" | xargs -0 grep "$@"; }

# Outside the lint: rules for working on this repo (.claude/).
FILES=$(ls_files '*.md' | grep -vE '^\.claude/')
[ -n "$FILES" ] || { echo "ERROR no .md files — run in the regent repo"; exit 2; }
# Decision records deliberately name retired commands and removed files — sections 3, 4 and 6
# skip them. Add only decision-register files here, not regular documentation.
DECISION_DOCS='^docs/roadmap\.md$'
REFS=$(echo "$FILES" | grep -vE "$DECISION_DOCS")
# Plans name the files that their later steps create — only section 4 (missing files) skips them.
PLAN_DOCS='^docs/plans/'
PATH_REFS=$(echo "$REFS" | grep -vE "$PLAN_DOCS")

frontmatter() { awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } NR > 1 { print }' "$1"; }

# --- 1. Agents: frontmatter recognized by Claude Code ------------------------------------
for f in agents/*.md; do
  n=$(basename "$f" .md)
  fm=$(frontmatter "$f")
  echo "$fm" | grep -qx "name: $n"                                 || err "$f: field name ≠ file name ($n)"
  echo "$fm" | grep -qE '^model: (opus|sonnet|haiku|inherit)$'     || err "$f: missing valid model field"
  echo "$fm" | grep -qE '^tools: .+'                               || err "$f: missing tools field"
  echo "$fm" | grep -qE '^effort: (low|medium|high|xhigh|max)$'     || err "$f: missing valid effort field (CONTRIBUTING.md — agents)"
  echo "$fm" | grep -qE '^description:'                            || err "$f: missing description field"
done

# --- 2. Skills: frontmatter, name without suffix, heading, permissions -------------------
MODEL_INVOCABLE='status'
for f in skills/*/SKILL.md; do
  n=$(basename "$(dirname "$f")")
  fm=$(frontmatter "$f")
  case "$n" in *-sdd) err "$f: skill with -sdd suffix (the regent: namespace replaces the suffix)" ;; esac
  echo "$fm" | grep -qE '^description: .+' || err "$f: missing description in frontmatter"
  grep -qE "^# /regent:$n( |$)" "$f"        || err "$f: missing heading '# /regent:$n'"
  # The user runs skills; the model may invoke on its own only those in MODEL_INVOCABLE (read-only).
  case " $MODEL_INVOCABLE " in
    *" $n "*) ! echo "$fm" | grep -qx 'disable-model-invocation: true' || err "$f: a MODEL_INVOCABLE skill must not have disable-model-invocation" ;;
    *)        echo "$fm" | grep -qx 'disable-model-invocation: true' || err "$f: missing disable-model-invocation: true (the user runs this skill)" ;;
  esac
  tools=$(echo "$fm" | sed -n 's/^allowed-tools: //p')
  if [ -n "$tools" ]; then
    # Agent is the subagent tool; Task is its old name, still an alias — accept either
    if grep -qE '(Agent|Task) tool|\((Agent|Task)\)' "$f" && ! echo "$tools" | grep -qE '(^|, *)(Agent|Task)(,|$)'; then
      err "$f: delegates through Agent, but allowed-tools lacks Agent"
    fi
    for t in AskUserQuestion SendMessage; do
      if grep -q "$t" "$f" && ! echo "$tools" | grep -qE "(^|, *)$t(,|$)"; then
        err "$f: uses $t, but allowed-tools does not list it"
      fi
    done
    if grep -q 'sdd-check.sh' "$f" && ! echo "$tools" | grep -qE '(^|, *)Bash(,|$)|sdd-check\.sh'; then
      err "$f: calls sdd-check.sh, but allowed-tools does not allow it"
    fi
  fi
done

# Plugin agents are named regent:<agent> — delegation by the bare name does not reach the subagent.
for a in agents/*.md; do
  n=$(basename "$a" .md)
  hits=$(grep -n "\`$n\`" skills/*/SKILL.md context/*.md 2>/dev/null)
  [ -z "$hits" ] || err "reference to agent $n without the regent: prefix — $hits"
done

# --- 3. References to skills and agents lead to existing files ---------------------------
refs=$(in_files "$REFS" -ohE '/regent:[a-z]+(-[a-z]+)*' | sort -u)
for r in $refs; do
  [ -f "skills/${r#/regent:}/SKILL.md" ] || err "reference to missing skill $r: $(in_files "$REFS" -l -- "$r" | tr '\n' ' ')"
done
arefs=$(in_files "$REFS" -ohE '(^|[^/a-z])regent:[a-z]+(-[a-z]+)*' \
  | sed -E 's/^[^r]*//' | sort -u)
for r in $arefs; do
  n=${r#regent:}
  [ -f "agents/$n.md" ] || [ -f "skills/$n/SKILL.md" ] || err "reference to missing agent $r: $(in_files "$REFS" -l -- "$r" | tr '\n' ' ')"
done

# --- 4. References to framework files lead to existing files -----------------------------
# The path must start with a framework directory — `ai/docs/...` are project files, not framework files.
paths=$(in_files "$PATH_REFS" -ohE '(^|[^A-Za-z0-9_./~-])(\$\{CLAUDE_PLUGIN_ROOT\}/)?(agents|skills|templates|scripts|docs|context)/[A-Za-z0-9_./-]+\.(md|sh|template)' \
  | sed -E 's#^[^A-Za-z$]##; s#^\$\{CLAUDE_PLUGIN_ROOT\}/##' | sort -u)
for p in $paths; do
  [ -e "$p" ] || err "reference to missing file $p: $(in_files "$PATH_REFS" -l -- "$p" | tr '\n' ' ')"
done

# --- 5. Skill and agent tables match the directories --------------------------------------
for f in skills/*/SKILL.md; do
  n="/regent:$(basename "$(dirname "$f")")"
  for doc in context/sdd-map.md README.md; do
    grep -qE "^\| \`$n\` \|" "$doc" || err "$doc: $n missing from the skills table"
  done
done
for f in agents/*.md; do
  n=$(basename "$f" .md)
  for doc in context/sdd-map.md README.md; do
    grep -q "\`regent:$n\`" "$doc" || err "$doc: agent regent:$n missing"
  done
done
nc=$(ls skills/*/SKILL.md | wc -l | tr -d ' ')
na=$(ls agents/*.md | wc -l | tr -d ' ')
grep -qE "# $nc skills" README.md    || err "README.md: the repo tree gives a skill count other than $nc"
grep -qE "# $na subagents" README.md || err "README.md: the repo tree gives an agent count other than $na"
for s in scripts/*.sh scripts/autopilot/*.sh scripts/hooks/*.sh; do
  grep -q "$s" docs/README.md || err "docs/README.md: script $s missing from the Scripts table"
done

# --- 5b. Plugin hooks and context ----------------------------------------------------------
# Every script in hooks/hooks.json and every context/ file injected by session-context.sh exists.
if [ -f hooks/hooks.json ]; then
  for p in $(grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9_./-]+' hooks/hooks.json | sed 's#^\${CLAUDE_PLUGIN_ROOT}/##' | sort -u); do
    [ -e "$p" ] || err "hooks/hooks.json: missing file $p"
  done
  for c in $(grep -oE 'session-context\.sh\\?"? +[a-z]+ +[a-z]+ +[A-Za-z0-9_.-]+' hooks/hooks.json | awk '{ print $NF }' | sort -u); do
    [ -f "context/$c" ] || err "hooks/hooks.json: missing context file context/$c"
  done
else
  err "missing hooks/hooks.json"
fi
# Claude Code truncates one hook's output to 10,000 characters; bytes ≥ characters, so 9000 B leaves headroom.
for f in context/*.md; do
  b=$(wc -c < "$f" | tr -d ' ')
  [ "$b" -le 9000 ] || err "$f: $b B > 9000 B — the hook will truncate the context; split the file and add an entry in hooks/hooks.json"
done
# The unattended rules (context/autopilot.md, and the step rules in context/autopilot-steps.md and autopilot-verify.md; their size: the check
# above) name each skill step they replace as `/regent:<skill>` › `<heading>` on one line: every quoted heading starts
# a heading line in skills/<skill>/*.md, so a renamed step fails here instead of leaving a rule that points nowhere.
if [ -f context/autopilot.md ]; then
  steps=$(LC_ALL=C awk '{ n = split($0, p, "`"); s = ""
      for (i = 2; i <= n; i += 2) {
        if (p[i] ~ /^\/regent:[a-z-]+$/) s = substr(p[i], 9)
        else if (p[i] ~ /^#+ / && s != "") print FILENAME "\t" s "\t" p[i]
      } }' context/autopilot*.md)
  [ -n "$steps" ] || err "context/autopilot*.md: no skill step quoted as \`/regent:<skill>\` › \`<heading>\`"
  while IFS="$(printf '\t')" read -r f s h; do
    [ -n "$s" ] || continue
    if [ ! -f "skills/$s/SKILL.md" ]; then err "$f: skill /regent:$s does not exist"; continue; fi
    LC_ALL=C awk -v h="$h" 'index($0, h) == 1 { f = 1 } END { exit !f }' "skills/$s"/*.md \
      || err "$f: /regent:$s has no step heading '$h'"
  done <<EOF
$steps
EOF
fi
# The autopilot security park rule (scripts/autopilot/rules.sh rule_security) reads the verify skill's security stage
# from verification.md: the stage heading and its row in the stage table must stay as the rule names them.
if [ -f scripts/autopilot/rules.sh ]; then
  sh_=$(sed -n "s/^SECURITY_STAGE_HEADING='\(.*\)'\$/\1/p" scripts/autopilot/rules.sh)
  sr_=$(sed -n "s/^SECURITY_STAGE_ROW='\(.*\)'\$/\1/p" scripts/autopilot/rules.sh)
  if [ -z "$sh_" ] || [ -z "$sr_" ]; then
    err "scripts/autopilot/rules.sh: SECURITY_STAGE_HEADING / SECURITY_STAGE_ROW missing"
  else
    LC_ALL=C awk -v h="$sh_" 'index($0, h) == 1 { f = 1 } END { exit !f }' skills/verify/SKILL.md \
      || err "skills/verify/SKILL.md: no stage heading '$sh_' — scripts/autopilot/rules.sh (rule_security) relies on it"
    LC_ALL=C awk -F '|' -v r="$sr_" '{ s = $3; gsub(/^[ \t]+|[ \t]+$/, "", s) } /^\|/ && s == r { f = 1 } END { exit !f }' skills/verify/SKILL.md \
      || err "skills/verify/SKILL.md: no '| n | $sr_ |' row in the verification.md stage table — scripts/autopilot/rules.sh (rule_security) relies on it"
  fi
fi
# A loaded skill stays in context for the whole session — every byte of SKILL.md is a recurring cost.
# The cap is the largest SKILL.md when it was set (init, 18852 B) rounded up; lower it as skills shrink.
SKILL_MAX=19000
for f in skills/*/SKILL.md; do
  b=$(wc -c < "$f" | tr -d ' ')
  [ "$b" -le "$SKILL_MAX" ] || err "$f: $b B > $SKILL_MAX B — the skill stays in context all session; move long procedures to supporting files next to SKILL.md (see skills/propose/)"
done

# --- 5c. One stage table: /regent:status, the board page and its documentation ---------------
# "Where am I?" lives in three places: skills/status/SKILL.md Step 3.7 (the source — what the model tells the
# user), STAGES in templates/dashboard-lib.js (what stageOf() puts on a card) and the table under "Columns" in
# docs/dashboard.md. Compared here: the stage names and the /regent: command of the next step (skill ↔ page),
# and stage, column, flag and command of every row (page ↔ docs). Rows only the board has carry no stage name.
STAGE_SKILL=skills/status/SKILL.md
STAGE_LIB=templates/dashboard-lib.js
STAGE_DOC=docs/dashboard.md
# st_diff <have> <want> <file of want> <file of have>: an ERROR per row of <want> that <have> lacks
st_diff() {
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    err "stage table: $(printf '%s' "$l" | awk -F'\t' '{
      printf "stage \"%s\"", ($1 == "" ? "—" : $1)
      if (NF == 2) printf " → /regent:%s", $2; else printf " (column \"%s\", flag \"%s\", command \"%s\")", $2, $3, $4 }') is in $3, not in $4"
  done <<EOF_ST
$(printf '%s\n' "$2" | HAVE=$1 awk 'BEGIN { n = split(ENVIRON["HAVE"], h, "\n"); for (i = 1; i <= n; i++) have[h[i]] = 1 } $0 != "" && !($0 in have)')
EOF_ST
}
# skill: "stage<TAB>command" per row of the first table of Step 3.7
st_skill=$(awk -F'|' '
  /^## Step 3\.7/ { on = 1; next }
  on && /^## / { on = 0 }
  on && n && !/^\|/ { on = 0 }
  on && /^\|/ {
    if (++n <= 2) next
    s = $3; gsub(/^[ \t]+|[ \t]+$/, "", s)
    c = ""; if (match($4, /\/regent:[a-z-]+/)) c = substr($4, RSTART + 8, RLENGTH - 8)
    print s "\t" c
  }' "$STAGE_SKILL" 2>/dev/null)
# page: "stage<TAB>column label<TAB>flag<TAB>command" per row of STAGES (between the stage-table markers)
st_lib=$(awk '
  function val(l, k,   s) {
    if (!match(l, k ": \"[^\"]*\"")) return ""
    s = substr(l, RSTART, RLENGTH); sub(/^[^"]*"/, "", s); sub(/"$/, "", s)
    return s
  }
  /stage-table:begin/ { on = 1; next }
  /stage-table:end/ { on = 0 }
  !on { next }
  /label: "/ { lab[val($0, "id")] = val($0, "label"); next }
  /stage: "/ { c = val($0, "col"); print val($0, "stage") "\t" (c in lab ? lab[c] : "?" c) "\t" val($0, "flag") "\t" val($0, "cmd") }
  ' "$STAGE_LIB" 2>/dev/null)
# docs: the same four fields per row of the first table under "## Columns" ("—" = none)
st_doc=$(awk -F'|' '
  /^## Columns/ { on = 1; next }
  on && /^## / { on = 0 }
  on && n && !/^\|/ { on = 0 }
  on && /^\|/ {
    if (++n <= 2) next
    for (i = 2; i <= 5; i++) {
      v = $i; gsub(/`/, "", v); gsub(/^[ \t]+|[ \t]+$/, "", v)
      if (v == "—") v = ""
      sub(/^\/regent:/, "", v); f[i] = v
    }
    print f[2] "\t" f[3] "\t" f[4] "\t" f[5]
  }' "$STAGE_DOC" 2>/dev/null)
st_named=$(printf '%s\n' "$st_lib" | awk -F'\t' '$1 != "" { print $1 "\t" $4 }')
if [ -z "$st_skill" ]; then err "$STAGE_SKILL: no stage table under '## Step 3.7' — the stage lint has nothing to compare"
elif [ -z "$st_named" ]; then err "$STAGE_LIB: no STAGES rows between the stage-table:begin / stage-table:end markers"
elif [ -z "$st_doc" ]; then err "$STAGE_DOC: no stage table under '## Columns'"
else
  # the skill is the source: a difference with it is fixed in the page, then in the docs
  st_before=$errors
  st_diff "$st_named" "$st_skill" "$STAGE_SKILL (Step 3.7)" "$STAGE_LIB (STAGES)"
  st_diff "$st_skill" "$st_named" "$STAGE_LIB (STAGES)" "$STAGE_SKILL (Step 3.7)"
  [ $errors -ne $st_before ] || [ "$st_skill" = "$st_named" ] \
    || err "stage table: $STAGE_LIB (STAGES) lists the stages in another order than $STAGE_SKILL (Step 3.7)"
  st_diff "$st_doc" "$st_lib" "$STAGE_LIB (STAGES)" "$STAGE_DOC (Columns)"
  st_diff "$st_lib" "$st_doc" "$STAGE_DOC (Columns)" "$STAGE_LIB (STAGES)"
  # the one flag the skill words outside its table: the drift warning under it
  st_drift=$(printf '%s\n' "$st_lib" | awk -F'\t' '$1 == "" && $3 ~ /after verification/ { print $3 }')
  [ -n "$st_drift" ] || err "$STAGE_LIB (STAGES): no row for code moved after verification (the drift warning of $STAGE_SKILL Step 3.7)"
  [ -z "$st_drift" ] || awk '/^## Step 3\.7/ { on = 1; next } on && /^## / { on = 0 } on' "$STAGE_SKILL" | grep -qF -- "$st_drift" \
    || err "stage table: flag \"$st_drift\" of $STAGE_LIB (STAGES) is not in the drift warning of $STAGE_SKILL (Step 3.7)"
fi

# --- 5d. One subagent budget: context/sdd.md and the board page ------------------------------
# The Usage tab compares subagent runs with BUDGET of the page's logic; context/sdd.md (Subagent budget) is the
# source. Per size and command the high end of the range ("2-3" → 3), and the whole cycle ("≤ 11" → 11).
BUDGET_DOC=context/sdd.md
# doc: "size<TAB>command<TAB>ceiling" per cell of the first table under "## Subagent budget"
bu_doc=$(awk -F'|' '
  /^## Subagent budget/ { on = 1; next }
  on && /^## / { on = 0 }
  on && n && !/^\|/ { on = 0 }
  on && /^\|/ {
    if (++n == 1) {
      for (i = 3; i < NF; i++) { c = $i; if (match(c, /\/regent:[a-z-]+/)) c = substr(c, RSTART + 8, RLENGTH - 8); else if (c ~ /whole cycle/) c = "cycle"; else c = "?"; col[i] = c }
      next
    }
    if (n == 2) next
    sz = $2; gsub(/[^SML]/, "", sz); sz = substr(sz, 1, 1)
    for (i = 3; i < NF; i++) { v = $i; gsub(/[^0-9-]/, "", v); sub(/^.*-/, "", v); print sz "\t" col[i] "\t" v }
  }' "$BUDGET_DOC" 2>/dev/null)
# page: the same per "S: { propose: 3, … }" line between the budget-table markers
bu_lib=$(awk '
  /budget-table:begin/ { on = 1; next }
  /budget-table:end/ { on = 0 }
  on && match($0, /^[ \t]*[A-Z]+:/) {
    sz = substr($0, RSTART, RLENGTH); gsub(/[ \t:]/, "", sz); s = substr($0, RSTART + RLENGTH)
    while (match(s, /[a-z]+: *[0-9]+/)) { kv = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH); split(kv, p, /: */); print sz "\t" p[1] "\t" p[2] }
  }' "$STAGE_LIB" 2>/dev/null)
if [ -z "$bu_doc" ]; then err "$BUDGET_DOC: no table under '## Subagent budget' — the budget lint has nothing to compare"
elif [ -z "$bu_lib" ]; then err "$STAGE_LIB: no BUDGET rows between the budget-table:begin / budget-table:end markers"
elif [ "$bu_doc" != "$bu_lib" ]; then
  err "subagent budget: $STAGE_LIB (BUDGET) differs from $BUDGET_DOC (Subagent budget) — size, command, ceiling:$(printf '\n%s' "$(diff -U 0 <(printf '%s\n' "$bu_doc") <(printf '%s\n' "$bu_lib") | sed 1,2d | grep '^[-+]' | sed "s|^-|  $BUDGET_DOC: |; s|^+|  $STAGE_LIB: |")")"
fi

# --- 6. Retired names do not come back -----------------------------------------------------
# Old command names with the -sdd suffix (before the plugin) are retired too.
RETIRED='devops-engineer|templates/docs/deployment\.md|[a-z]+(-[a-z]+)*-sdd([^a-z-]|$)'
hits=$(in_files "$REFS" -nE "$RETIRED")
[ -z "$hits" ] || err "retired name in content: $hits"

# --- 6b. Language: artifacts are English ---------------------------------------------------
# Polish characters are allowed only where they are data: test fixtures, eval data (the notes-app project and the user prompts in case.yaml — a
# Polish-speaking user on a project with Polish docs) and this file (the pattern below).
PL='ą|ć|ę|ł|ń|ó|ś|ź|ż|Ą|Ć|Ę|Ł|Ń|Ó|Ś|Ź|Ż'
hits=$(ls_files \
  | grep -vE '^(scripts/framework-lint\.sh|scripts/tests/|evals/[^/]+/fixtures/|evals/[^/]+/[^/]+/case\.yaml$)' \
  | while IFS= read -r f; do [ -f "$f" ] && grep -lE "$PL" "$f" 2>/dev/null; done)
[ -z "$hits" ] || err "Polish text outside allowed data (rule \"Language\" in context/role.md): $(echo "$hits" | tr '\n' ' ')"

# --- 7. Regressions: fixed prompt bugs do not come back ------------------------------------
# forbid <file> <ERE regex> <reason> — the pattern must NOT occur
# require <file> <ERE regex> <reason> — the pattern MUST occur
forbid()  { ! grep -qE -- "$2" "$1" || err "$1: regression — $3 (pattern: $2)"; }
require() {   grep -qE -- "$2" "$1" || err "$1: regression — $3 (missing: $2)"; }

# (the list grows with fixes — add an entry in the same commit as the fix)
forbid  skills/archive/SKILL.md        'Replace the old behavior with the new|append method' "MODIFIED replaces the whole block, not a fragment"
require templates/spec-template.md     'Removed AC'                             "MODIFIED lists removed AC explicitly"
require agents/spec-writer.md          'full REQ block'                         "spec-writer copies the whole REQ block into MODIFIED"
forbid  templates/proposal-template.md '^## Acceptance Criteria'                "AC live only in the delta (one source of AC)"
forbid  skills/propose/SKILL.md        'solution, AC \(Given-When-Then\)'       "AC live only in the delta (one source of AC)"
forbid  agents/qa-engineer.md          'REQ-XXX-1'                              "one ID format: REQ-NNN/AC-n"
forbid  skills/propose/SKILL.md        '^## Tests$'                             "tests belong to their task (horizontal slicing)"
forbid  skills/propose/review.md       '^## Tests$'                             "tests belong to their task (horizontal slicing)"
require agents/architect.md            'API↔UI contract in the "API / Interface Contract" section'  "the contract under the template's name — FE and BE agents look for it"
require agents/spec-writer.md          'verification'                           "every task says how to check it is done"
require skills/propose/SKILL.md        'resume the same .regent:spec-writer.'   "tasks.md is written after design.md"
require templates/proposal-template.md '^## Decisions and assumptions'          "Challenge answers survive the session"
require skills/propose/challenge.md    '□ GAPS'                                 "Challenge looks for behavior gaps, not only for the sense of the change"
require skills/propose/SKILL.md        '^## Step 2\.5: Consistency check'       "artifact mismatch caught before the code"
require skills/propose/review.md       'Reviewer checklist'                     "Draft review has an order and criteria"
require agents/spec-writer.md          '^## Self-check'                         "spec-writer checks spec quality before the report"
require agents/code-reviewer.md        'design\.md'                             "the reviewer compares code with design.md"
require agents/code-reviewer.md        'unrequested'                            "the reviewer detects out-of-scope code"
forbid  agents/code-reviewer.md        '^\| .partial. \|'                        "gap type incomplete ≠ status ⚠️ PARTIAL"
require agents/spec-writer.md          'first specification of existing'        "brownfield: undescribed behavior goes into ADDED"
require skills/apply/SKILL.md          '^## Step 4\.5: Change of course'        "a discovery during apply updates the plan with consent"
require skills/apply/SKILL.md          'One run = a new subagent'               "the next task does not go through SendMessage to an agent after its report — context grows with every task"
require agents/backend-dev.md          'SCOPE:'                                 "the dev does not narrow AC silently"
require agents/frontend-dev.md         'SCOPE:'                                 "the dev does not narrow AC silently"
require templates/design-template.md   '^## Deviations from principles'         "a deviation from MUST has a justification"
require skills/bugfix/SKILL.md         'Reproduce the original symptom'         "bugfix confirms the symptom is gone, not only green tests"
forbid  skills/verify/SKILL.md         'Happy path (from|of) AC-1'              "AC-1 without REQ is ambiguous — smoke from design.md"
require skills/archive/SKILL.md        'sdd-check.sh postmerge'                 "merge into the main spec checked by the script"
require skills/archive/SKILL.md        'sdd-check.sh preflight'                 "delta checked before the merge"
forbid  agents/backend-dev.md          'test contains the AC ID'                "REQ/AC numbers are local — they do not go into the code"
forbid  agents/frontend-dev.md         'test contains the AC ID'                "REQ/AC numbers are local — they do not go into the code"
require skills/explore/SKILL.md        'One candidate = one SDD change'         "discovery cuts an initiative into propose → archive changes"
require skills/explore/SKILL.md        'Candidate 1 = walking skeleton'         "discovery starts with an end-to-end slice, not with the foundation"
forbid  skills/status/SKILL.md         'git rev-parse HEAD`\)\. [Dd]ifference'  "drift by the change's files, not by the HEAD hash"
forbid  skills/explore/SKILL.md        'ai/product'                             "discovery without a live backlog in ai/ — candidates 2..N go to the tracker"
require context/sdd.md                 'no body and no footers'                 "commit without a footer — git-guard rejects attribution, every bounce costs a turn"
require hooks/hooks.json               'subagent sdd subagent\.md'               "the subagent gets the subagent contract"
require hooks/hooks.json               'session autopilot autopilot\.md'          "an unattended session gets its rules (REGENT_AUTOPILOT=1)"
require hooks/hooks.json               'session autopilot autopilot-steps\.md'    "an unattended session gets the step rules and the Rework rule"
require hooks/hooks.json               'session autopilot autopilot-verify\.md'   "an unattended session gets the rules of /regent:verify"
forbid  hooks/hooks.json               'subagent autopilot'                       "subagents keep their contract: they never ask, so they get no unattended rules"
forbid  skills/apply/SKILL.md          'regent\.sh|task packet'                 "task CLI removed — apply works on files"
require context/role.md                '^## Language'                           "English tokens, artifact prose in the .claude/regent.conf language, conversation in the user's language"
forbid  context/role.md                'No exceptions'                          "the artifact language comes from .claude/regent.conf — no blanket English rule"
for f in agents/*.md skills/*/SKILL.md templates/*.md templates/docs/*.md; do
  forbid "$f" '[Ii]n (Polish|English)([^a-z]|$)' "the artifact language is set only by the \"Language\" rule in context/role.md"
done
for f in skills/*/SKILL.md; do
  forbid "$f" '^Timeline:' "the model does not measure time — a duration estimate only costs tokens"
done
forbid  hooks/hooks.json               'subagent sdd sdd-map\.md'                "skill map only in the main session — the subagent does not need it"

forbid  skills/init/SKILL.md           '"command": "f=.*git-guard\.sh'            "the plugin registers git-guard (hooks/hooks.json), not an entry in the project"
require hooks/hooks.json               'scripts/hooks/git-guard\.sh'           "the plugin registers git-guard"

# --- 8. Scripts: syntax and tests in every available bash ----------------------------------
# The syntax pass covers every script, the sourced ones of scripts/autopilot/ and scripts/lib/ too — a test that
# sources a file is no syntax check of it.
# /bin/bash on macOS is 3.2 — bash from PATH is often newer (Homebrew) and hides 3.2 syntax errors.
shells=$( { [ -x /bin/bash ] && echo /bin/bash; command -v bash; } | awk '!seen[$0]++')
for sh in $shells; do
  for f in scripts/*.sh scripts/hooks/*.sh scripts/autopilot/*.sh scripts/lib/*.sh; do
    [ -f "$f" ] || continue
    "$sh" -n "$f" 2>/dev/null || err "$f: syntax error in $sh ($("$sh" -c 'echo $BASH_VERSION'))"
  done
  for t in scripts/tests/*.test.sh; do
    [ -f "$t" ] || continue
    res=$("$sh" "$t" 2>&1) || err "$t [$sh]: $(printf '%s\n' "$res" | tail -1)"
  done
done

# --- 8b. Node tests of the board page's logic (templates/dashboard-lib.js) -------------------
# Node is needed only here (the plugin runs without it): no Node 18+ → SKIP, not an error.
if command -v node >/dev/null 2>&1 && node -e 'process.exit(+process.versions.node.split(".")[0] >= 18 ? 0 : 1)' 2>/dev/null; then
  for t in scripts/tests/*.test.js; do
    [ -f "$t" ] || continue
    if res=$(node --test "$t" 2>&1); then
      echo "OK    $t: $(printf '%s\n' "$res" | sed -n 's/^[^a-z]*pass \([0-9][0-9]*\)$/\1/p' | head -n 1) tests passed (node $(node --version))"
    else
      err "$t: node tests failed — run: node --test $t"
      printf '%s\n' "$res" | grep -E '^[[:space:]]*(not ok|✖)' | head -n 20 | sed 's/^/      /'
    fi
  done
else
  echo "SKIP  scripts/tests/*.test.js — Node 18+ not found (dev-only dependency: the page logic tests did not run)"
fi

# --- 9. Release: every change on main ships under a new version ---------------------------
# Claude Code updates the plugin only when plugin.json "version" changes, so a tagged version on
# another commit means a change without a bump (teammates would get different code under one version).
version=$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' .claude-plugin/plugin.json)
echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || err ".claude-plugin/plugin.json: version '$version' is not semver x.y.z"
grep -q "^## \[$version\]" CHANGELOG.md || err "CHANGELOG.md: no '## [$version]' entry"
if tagged=$(git rev-parse -q --verify "refs/tags/v$version^{commit}" 2>/dev/null) \
   && [ "$tagged" != "$(git rev-parse HEAD 2>/dev/null)" ]; then
  # Work in progress off main (a feature branch, or a detached HEAD): the bump comes with the MR, so while
  # CHANGELOG.md has entries under [Unreleased] it is a WARN — on a local run only. In CI (CI set, as GitLab CI and
  # GitHub Actions do; they check out a detached HEAD), on main, or with no unreleased entry, it stays an
  # ERROR. An entry = any line but a "###" heading or a blank one.
  branch=$(git symbolic-ref -q --short HEAD 2>/dev/null)
  unreleased=$(awk '/^## \[Unreleased\]/ { f = 1; next } /^## / { f = 0 } f && !/^###/ && /[^[:space:]]/' CHANGELOG.md)
  if [ -z "${CI:-}" ] && [ "$branch" != main ] && [ -n "$unreleased" ]; then
    warn "v$version is already released — unreleased work in CHANGELOG [Unreleased]; make bump VERSION=<next> before the MR (CONTRIBUTING.md → Releases)"
  else
    err "v$version is already released — make bump VERSION=<next> (CONTRIBUTING.md → Releases)"
  fi
fi
require skills/explore/SKILL.md        'names no paths to write'                "explore stays read-only: regent:architect writes only the paths a prompt names"
forbid  skills/propose/SKILL.md        'return the full artifact content'        "subagents write the Draft files themselves — content crosses the context once"
require agents/architect.md            'Write in one turn:'                      "the architect writes many files after reading code — it must not resend its context per file"
forbid  context/subagent.md            'one turn'                                "one-turn writing is the architect's rule only — in the subagent contract it broke /regent:propose"
require agents/spec-writer.md          'Total: N tasks \| Size: S/M/L'          "spec-writer writes tasks.md itself — the size line the budget reads must stay in its format"
forbid  agents/spec-writer.md          'you return their full'                   "subagents write the Draft files themselves — content crosses the context once"
for f in agents/architect.md agents/spec-writer.md; do
  forbid "$f" 'content for the main session to write|\{full content\}' "report formats list written paths, never file content"
done
forbid  Makefile                       'regent\.git\\?#stable'                   "installs follow main; releases are tags, not a stable branch"
forbid  templates/project-settings.json.template '"ref"'                        "the project entry must match the plain user source (no ref)"

echo "RESULT: $([ $errors -gt 0 ] && echo ERROR || { [ $warnings -gt 0 ] && echo WARN || echo OK; }) (errors=$errors warnings=$warnings)"
[ $errors -eq 0 ]
