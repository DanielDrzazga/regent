#!/usr/bin/env bash
# Tests for scripts/autopilot/attention.sh — human.tsv (what waits for a person), the park headline, the
# regent-why:<category> labels. The functions run in a bash that sources autopilot.sh (no command), in a fixture project,
# with `trk` stubbed to a log; no network, no tracker, no claude.
# Usage: bash scripts/tests/autopilot-attention.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
export REGENT_DASHBOARD=0   # no board builds in the background of a test (step.sh board_build)
HERE=$(cd "$(dirname "$0")" && pwd)
AP="$HERE/../autopilot.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-attention-test.XXXXXX")
[ -n "$T" ] && [ -d "$T" ] || { echo "autopilot-attention.test.sh: no temp directory"; exit 1; }
trap '[ -n "${KEEP_TMP:-}" ] || rm -rf "$T"' EXIT
T=$(cd "$T" && pwd)
pass=0
fail=0
name=""
out=""
code=0

export TZ=UTC LC_ALL=C
NOW=1794830400                    # Mon 2026-11-16 12:00 UTC
P="$T/proj"; H="$T/aphome"
mkdir -p "$P/ai/docs" "$H" "$T/home"
echo "# Architecture" > "$P/ai/docs/architecture.md"
printf '%s\n' "enabled = true" "tracker = github" "tracker.project = acme/app" "allowed_authors = alice,Bob" "schedule.window = 00:00-00:00" > "$P/ai/autopilot.conf"
TAB=$(printf '\t')
PD="$H/proj-$(cd "$P" && pwd | cksum | cut -d' ' -f1)"
HF="$PD/human.tsv"

# run <script>: the script after sourcing autopilot.sh and loading the config; a tick directory and a `trk` that logs
run() {
  mkdir -p "$PD"
  out=$(cd "$P" && env HOME="$T/home" REGENT_AUTOPILOT_HOME="$H" REGENT_AUTOPILOT_ENV="$T/none.env" REGENT_AUTOPILOT_NOW="$NOW" \
    ATTN_TEST_LOG="$T/trk.log" "$BASH" -c '
      . "$1"; config_load >/dev/null || exit 9
      TICK_TMP=$(mktemp -d "$2/tick.XXXXXX") || exit 9
      trk() { printf "TRK %s\n" "$*" >> "$ATTN_TEST_LOG"; }
      eval "$3"' _ "$AP" "$PD" "$1" 2>&1)
  code=$?
}
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_eq()  { [ "$1" = "$2" ] && ok || bad "expected '$2', got '$1'"; }
expect_has() { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not() { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
reset() { rm -rf "$PD" "$T/trk.log"; mkdir -p "$PD"; }

# ------------------------------------------------------------------ attn_clean
name="attn_clean: tab, CR and LF become spaces, other control characters go, spaces squeezed, empty → -"
run 'attn_clean "$(printf "a\tb\r\nc\001d   e")"'
expect_eq "$out" "a b cd e"
run 'attn_clean ""'; expect_eq "$out" "-"
run 'attn_clean "$(printf "\t \001")"'; expect_eq "$out" "-"

name="attn_clean: cut to 160 bytes at a UTF-8 boundary, never inside a character"
run 'attn_clean "$(printf "ó%.0s" $(seq 1 100))" | wc -c | tr -d " "'
expect_eq "$out" "161"          # 80 two-byte characters + the newline of echo
run 'attn_clean "x$(printf "ó%.0s" $(seq 1 100))" | LC_ALL=C awk "{ print length(\$0) }"'
expect_eq "$out" "159"          # x + 79 characters: the 80th would end at byte 161
run 'attn_clean "$(printf "a%.0s" $(seq 1 300))" | LC_ALL=C awk "{ print length(\$0) }"'
expect_eq "$out" "160"

# ------------------------------------------------------------------ category, reason, to-do, headline
R="$T/reports"; mkdir -p "$R"
printf 'Regent autopilot: `apply` needed tools outside `allowed_tools` in ai/autopilot.conf (denied):\n\nBash(rm -rf x)\n\nWiden it.\n' > "$R/tools.md"
printf 'Regent autopilot: `apply` stopped by a park rule (docs/autopilot.md#park-rules):\n\n**Dependencies** (`dependencies = park`) — a person reviews:\n\n- package.json\n\n**Scope** (`scope = park`) — files:\n\n- src/x.ts\n' > "$R/rule.md"
printf 'Regent autopilot: `apply` stopped by a park rule (docs/autopilot.md#park-rules):\n\n**Scope** (`scope = park`) — files:\n\n- src/x.ts\n' > "$R/scope.md"
printf '## NEEDS HUMAN\n\n1. Which **auth** scheme: `basic` or token?\n2. Second question\n' > "$R/question.md"
printf 'Something plain went wrong.\n' > "$R/plain.md"

name="attn_cat: tools, rule, question (default, also for no report)"
run "attn_cat $R/tools.md"; expect_eq "$out" tools
run "attn_cat $R/rule.md"; expect_eq "$out" rule
run "attn_cat $R/question.md"; expect_eq "$out" question
run "attn_cat $R/missing.md"; expect_eq "$out" question
printf '## NEEDS HUMAN\n1. Which route?\n\nDenied tool calls in this session (allowed_tools, permission_mode):\n- Bash: curl x\n' > "$R/asked.md"
run "attn_cat $R/asked.md"; expect_eq "$out" question
run "attn_reason $R/asked.md"; expect_eq "$out" "Which route?"

name="attn_reason: the first question of a NEEDS HUMAN section; a park rule names its rules; else the first line"
run "attn_reason $R/question.md"; expect_eq "$out" "Which auth scheme: basic or token?"
run "attn_reason $R/rule.md"; expect_eq "$out" "apply stopped by a park rule — park rule: dependencies, scope"
run "attn_reason $R/scope.md"; expect_eq "$out" "apply stopped by a park rule — park rule: scope"
run "attn_reason $R/plain.md"; expect_eq "$out" "Something plain went wrong."
run "attn_reason $R/tools.md"; expect_has "apply needed tools outside allowed_tools in ai/autopilot.conf (denied)"

name="attn_todo: a text per kind and category"
run 'attn_todo needs-human tools'; expect_has "add the denied tools to allowed_tools in"
run 'attn_todo needs-human rule'; expect_has "revert the commits"
run 'attn_todo needs-human rework'; expect_has "raise rework.max_rounds"
run 'attn_todo needs-human split'; expect_has "/regent approve-split"
run 'attn_todo needs-human question'; expect_has "answer in a comment on the issue, then remove \`regent-needs-human\`"
run 'attn_todo needs-human archive 7-x'; expect_has "/regent:archive 7-x"
run 'attn_todo failed question'; expect_has "remove \`regent-failed\` to try again"
run 'attn_todo approve question'; expect_has "add \`regent-approved\`"
run 'attn_todo blocked-unknown -'; expect_has "Blocked by"

name="attn_prepare: the headline, the category, the label arguments (old regent-why labels removed)"
run "PICK_LABELS=regent,regent-needs-human,regent-why:tools; attn_prepare needs-human question $R/question.md; printf '%s\n' \"\$ATTN_HEAD\" \"\$ATTN_CAT\" \"\$ATTN_WHY\""
expect_has '**Regent autopilot needs you** — Which auth scheme: basic or token?. **To do:** answer in a comment on the issue, then remove `regent-needs-human`.'
expect_has "question"
expect_has "+regent-why:question -regent-why:tools"
run "PICK_LABELS=regent-why:rule; attn_prepare needs-human rule $R/rule.md; printf '%s\n' \"\$ATTN_WHY\""
expect_eq "$out" "+regent-why:rule"
run "attn_prepare needs-human rework '' 'rework.max_rounds (3) reached on branch regent/7'; printf '%s\n' \"\$ATTN_HEAD\" \"\$ATTN_CAT\""
expect_has "needs you** — rework.max_rounds (3) reached on branch regent/7. **To do:** raise rework.max_rounds"
run "ATTN_ARG=7-x attn_prepare needs-human archive '' 'archive of 7-x'; printf '%s\n' \"\$ATTN_CAT\" \"\$ATTN_TODO\""
expect_has "question"
expect_has "/regent:archive 7-x"
run "attn_prepare needs-human question ''; printf '%s\n' \"\$ATTN_HEAD\""
expect_has "a step needs your answer"

# ------------------------------------------------------------------ the file: attn_store, readers
name="no write without ATTN_WRITE=1, in shadow mode, or in select --print"
reset
run 'ATTN_WRITE=0; attn_list "1	alice	regent,regent-needs-human	2026-11-10T10:00:00Z	Add ping	2026-11-10T10:00:00Z	"; attn_end 10'
[ ! -e "$HF" ] && ok || bad "written without ATTN_WRITE"
run 'ATTN_WRITE=1; AP_SHADOW=1; attn_list "1	alice	regent,regent-needs-human	2026-11-10T10:00:00Z	Add ping	2026-11-10T10:00:00Z	"'
[ ! -e "$HF" ] && ok || bad "written in shadow mode"
run 'ATTN_WRITE=1; SELECT_PRINT=1; attn_list "1	alice	regent,regent-needs-human	2026-11-10T10:00:00Z	Add ping	2026-11-10T10:00:00Z	"'
[ ! -e "$HF" ] && ok || bad "written by select --print"
run 'ATTN_WRITE=1; SELECT_LIST=x; attn_list "1	alice	regent,regent-needs-human	2026-11-10T10:00:00Z	Add ping	2026-11-10T10:00:00Z	"'
[ ! -e "$HF" ] && ok || bad "written by the morning report"

LIST1="1${TAB}alice${TAB}regent,regent-needs-human,regent-why:tools${TAB}2026-11-10T10:00:00Z${TAB}Add ping${TAB}2026-11-10T10:00:00Z${TAB}
2${TAB}Bob${TAB}regent,regent-failed${TAB}2026-11-10T10:00:00Z${TAB}Fix the login${TAB}2026-11-10T10:00:00Z${TAB}
3${TAB}alice${TAB}regent,regent-spec-review${TAB}2026-11-10T10:00:00Z${TAB}Draft me${TAB}2026-11-10T10:00:00Z${TAB}
4${TAB}alice${TAB}regent,regent-spec-review,regent-approved${TAB}2026-11-10T10:00:00Z${TAB}Approved${TAB}2026-11-10T10:00:00Z${TAB}
5${TAB}alice${TAB}regent,regent-review${TAB}2026-11-10T10:00:00Z${TAB}In review${TAB}2026-11-10T10:00:00Z${TAB}
6${TAB}mallory${TAB}regent,regent-needs-human${TAB}2026-11-10T10:00:00Z${TAB}Foreign${TAB}2026-11-10T10:00:00Z${TAB}
7${TAB}alice${TAB}regent${TAB}2026-11-10T10:00:00Z${TAB}Plain${TAB}2026-11-10T10:00:00Z${TAB}"

export LIST1
name="attn_list: rows of the labels (needs-human, failed, approve, review), not foreign authors, not plain issues; header format"
reset
run "ATTN_WRITE=1; attn_list \"\$LIST1\"" 2>/dev/null
out=$(cat "$HF" 2>&1); code=$?
printf '%s\n' "$out" | head -n 1 | grep -qE "^#regent-human${TAB}1${TAB}$NOW${TAB}0${TAB}0\$" && ok || bad "header"
printf '%s\n' "$out" | awk -F '\t' 'NR > 1 { print $1 ":" $2 }' | tr '\n' ' ' > "$T/kinds"
expect_eq "$(cat "$T/kinds")" "needs-human:1 failed:2 approve:3 review:5 "
printf '%s\n' "$out" | awk -F '\t' 'NR > 1 && NF != 8 { bad = 1 } END { exit bad }' && ok || bad "a row without 8 fields"
printf '%s\n' "$out" | grep -q "^needs-human${TAB}1${TAB}-${TAB}$NOW${TAB}-${TAB}answer in a comment on the issue, then remove" && ok || bad "row 1: $(grep '^needs-human' "$HF")"
printf '%s\n' "$out" | grep -q "^needs-human${TAB}1${TAB}.*${TAB}https://github.com/acme/app/issues/1${TAB}Add ping\$" && ok || bad "row 1 url and title"

name="attn_list: a new row takes its reason from the local report; one it knows keeps step, since, reason and todo"
reset
run "ATTN_WRITE=1; mkdir -p \"$PD/wt/1-add-ping/.autopilot\" \"$PD/wt/1-add-ping/.git\"; cp $R/question.md \"$PD/wt/1-add-ping/.autopilot/propose-1.report.md\"; attn_list \"\$LIST1\"" 2>/dev/null
grep -q "^needs-human${TAB}1${TAB}-${TAB}$NOW${TAB}Which auth scheme" "$HF" && ok || bad "reason from the local report: $(grep '^needs-human' "$HF")"
printf '#regent-human\t1\t5\t6\t1\nneeds-human\t1\tpropose\t1000\tOld reason\tOld todo\thttps://example.invalid/1\tOld title\n' > "$HF"
run "ATTN_WRITE=1; REGENT_AUTOPILOT_NOW=$((NOW + 600)); attn_list \"\$LIST1\"" 2>/dev/null
grep -q "^needs-human${TAB}1${TAB}propose${TAB}1000${TAB}Old reason${TAB}Old todo${TAB}https://github.com/acme/app/issues/1${TAB}Add ping\$" "$HF" && ok || bad "carried: $(grep '^needs-human' "$HF")"

name="attn_list: a row whose label is gone is dropped and idle goes to 0; blocked rows of issues no longer listed go"
reset
printf '#regent-human\t1\t5\t6\t1\nneeds-human\t99\tpropose\t1000\tgone\ttodo\t-\tGone\nblocked\t7\t-\t1000\tblocked by 3\ttodo\t-\tPlain\nblocked\t98\t-\t1000\tblocked by 3\ttodo\t-\tNot listed\n' > "$HF"
run "ATTN_WRITE=1; attn_list \"\$LIST1\"" 2>/dev/null
grep -q "^needs-human${TAB}99" "$HF" && bad "the dropped row stays" || ok
grep -q "^blocked${TAB}7" "$HF" && ok || bad "a blocked row of a listed issue was dropped"
grep -q "^blocked${TAB}98" "$HF" && bad "a blocked row of an unlisted issue stays" || ok
head -n 1 "$HF" | grep -q "${TAB}6${TAB}0\$" && ok || bad "idle not reset: $(head -n 1 "$HF")"

name="attn_list: the file is written through a temporary file in its directory (no leftover)"
ls "$PD" | grep -q 'human.tsv.tmp' && bad "a temporary file is left: $(ls "$PD")" || ok

name="attn_list: a regent-why:* label without regent-needs-human is removed in one call (stale), never when the label is there"
reset
run "ATTN_WRITE=1; attn_list \"\$LIST1
8${TAB}alice${TAB}regent,regent-why:rule,regent-why:tools${TAB}2026-11-10T10:00:00Z${TAB}Answered${TAB}2026-11-10T10:00:00Z${TAB}\"" 2>/dev/null
[ "$(grep -c '^TRK' "$T/trk.log")" = 1 ] && ok || bad "trk calls: $(cat "$T/trk.log" 2>&1)"
grep -qx "TRK label 8 -regent-why:rule -regent-why:tools" "$T/trk.log" && ok || bad "label call: $(cat "$T/trk.log" 2>&1)"
run "ATTN_WRITE=1; SELECT_PRINT=1; SELECT_PREPARE=1; attn_list \"8${TAB}alice${TAB}regent,regent-why:rule${TAB}2026-11-10T10:00:00Z${TAB}Answered${TAB}2026-11-10T10:00:00Z${TAB}\"" 2>/dev/null
[ "$(grep -c '^TRK' "$T/trk.log")" = 1 ] && ok || bad "a print (prepare) run wrote to the tracker"

# ------------------------------------------------------------------ attn_park
name="attn_park: a row at once (since now), replaced when it exists; a new (kind, key) calls notify_park, a known one does not"
reset
run 'ATTN_WRITE=1; PICK_TITLE="Add ping"; notify_park() { printf "NOTIFY %s|%s|%s|%s|%s\n" "$@" >> "$ATTN_TEST_LOG.n"; }
  attn_prepare needs-human question "'"$R"'/question.md"; attn_park 1 needs-human propose
  attn_prepare needs-human tools "'"$R"'/tools.md"; attn_park 1 needs-human apply
  attn_park 2 failed apply'
grep -c "^needs-human${TAB}1${TAB}" "$HF" | grep -qx 1 && ok || bad "row 1 not replaced: $(cat "$HF")"
grep -q "^needs-human${TAB}1${TAB}apply${TAB}$NOW${TAB}apply needed tools" "$HF" && ok || bad "row 1: $(grep '^needs-human' "$HF")"
[ "$(wc -l < "$T/trk.log.n" | tr -d ' ')" = 2 ] && ok || bad "notify calls: $(cat "$T/trk.log.n" 2>&1)"
grep -qx "NOTIFY 1|needs-human|propose|Which auth scheme: basic or token?|https://github.com/acme/app/issues/1" "$T/trk.log.n" && ok || bad "notify args: $(cat "$T/trk.log.n" 2>&1)"
grep -q "^NOTIFY 2|failed|apply|" "$T/trk.log.n" && ok || bad "a failed park does not notify"
rm -f "$T/trk.log.n"
name="attn_park: without notify_park defined, nothing breaks and ATTN_NEW is set"
reset
run 'ATTN_WRITE=1; PICK_TITLE=T; attn_prepare needs-human question ""; attn_park 5 needs-human propose; echo "new=$ATTN_NEW"'
expect_has "new=1"
name="attn_park: nothing without ATTN_WRITE"
reset
run 'ATTN_WRITE=0; notify_park() { echo NOTIFIED; }; attn_prepare needs-human question ""; attn_park 5 needs-human propose'
[ ! -e "$HF" ] && ok || bad "written without ATTN_WRITE"
expect_not NOTIFIED

# ------------------------------------------------------------------ attn_end
name="attn_end: idle = 1 only for exit 10 with nothing picked; 0 for 0, 3, 12; kept for 2 and 11; qat = now"
reset
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10'
head -n 1 "$HF" | grep -q "^#regent-human${TAB}1${TAB}$NOW${TAB}$NOW${TAB}1\$" && ok || bad "exit 10: $(head -n 1 "$HF")"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=7; attn_end 10'
head -n 1 "$HF" | grep -q "${TAB}0\$" && ok || bad "exit 10 with a pick: $(head -n 1 "$HF")"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10; attn_end 3'
head -n 1 "$HF" | grep -q "${TAB}0\$" && ok || bad "exit 3: $(head -n 1 "$HF")"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10; attn_end 12'
head -n 1 "$HF" | grep -q "${TAB}0\$" && ok || bad "exit 12: $(head -n 1 "$HF")"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10; attn_end 11'
head -n 1 "$HF" | grep -q "${TAB}1\$" && ok || bad "exit 11 changed idle: $(head -n 1 "$HF")"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10; attn_end 2'
head -n 1 "$HF" | grep -q "${TAB}1\$" && ok || bad "exit 2 changed idle: $(head -n 1 "$HF")"
reset
run 'ATTN_WRITE=1; TICK_KEY=-; attn_end 11'
[ ! -e "$HF" ] && ok || bad "a tick that read no queue wrote the file (exit 11)"

name="attn_end: blocked rows from the SKIP lines of the choice (blocked by, blocked-unknown); since kept"
reset
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-
  printf "1\talice\tregent\t2026-11-10T10:00:00Z\tWaits\t2026-11-10T10:00:00Z\t\n2\talice\tregent\t2026-11-10T10:00:00Z\tCycle\t2026-11-10T10:00:00Z\t\n" > "$TICK_TMP/list.queue"
  printf "SKIP 1 blocked by 9, 10\nSKIP 2 blocked-unknown (a cycle of Blocked by lines)\nSKIP 3 regent-failed\n" > "$TICK_TMP/select.out"
  attn_end 10'
grep -q "^blocked${TAB}1${TAB}-${TAB}$NOW${TAB}blocked by 9, 10${TAB}.*${TAB}Waits\$" "$HF" && ok || bad "blocked row: $(cat "$HF")"
grep -q "^blocked-unknown${TAB}2${TAB}-${TAB}$NOW${TAB}blocked-unknown: a cycle of Blocked by lines${TAB}" "$HF" && ok || bad "blocked-unknown row: $(cat "$HF")"
grep -q "^[a-z-]*${TAB}3${TAB}" "$HF" && bad "a SKIP that is not a block became a row" || ok
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; printf "1\talice\tregent\t2026-11-10T10:00:00Z\tWaits\t2026-11-10T10:00:00Z\t\n" > "$TICK_TMP/list.queue"; printf "SKIP 1 blocked by 9\n" > "$TICK_TMP/select.out"; REGENT_AUTOPILOT_NOW=99999; attn_end 10'
grep -q "^blocked${TAB}1${TAB}-${TAB}$NOW${TAB}blocked by 9${TAB}" "$HF" && ok || bad "since not kept: $(grep '^blocked' "$HF")"
grep -q "^blocked${TAB}2${TAB}" "$HF" && bad "a blocked row that is no longer skipped stays" || ok

# ------------------------------------------------------------------ the readers
name="attn_header, attn_items: pure readers; archive rows from archive.parked (3 or 5 columns), skipped when the issue has a row"
reset
printf '#regent-human\t1\t100\t90\t1\nneeds-human\t7\tpropose\t50\tr\tt\thttps://x.invalid/7\tTitle seven\n' > "$HF"
printf '7-add-ping\t60\tneeds-human\tarchive failed\t7\nold-change\t70\tfailed\n9-other\t80\tfailed\tbroken\t9\n' > "$PD/archive.parked"
run "attn_header $PD"; expect_eq "$out" "100${TAB}90${TAB}1"
run "attn_items $PD"
expect_has "needs-human${TAB}7${TAB}propose${TAB}50${TAB}r${TAB}t"
expect_not "7-add-ping"
expect_has "archive${TAB}old-change${TAB}archive${TAB}70${TAB}archive of the change after its merge (failed)"
expect_has "archive${TAB}9-other${TAB}archive${TAB}80${TAB}broken${TAB}"
printf 'garbage\n' > "$HF"
run "attn_header $PD"; expect_eq "$out" ""
run "attn_items $PD"; expect_not "garbage"


# ------------------------------------------------------------------ the archive MR in review
name="attn_archive_mr: a review row (informational) for the open archive MR; only an https url is kept"
reset
run 'ATTN_WRITE=1; attn_archive_mr 7-add-ping https://git.invalid/acme/app/pull/12'
grep -q "^archive-review${TAB}7-add-ping${TAB}archive${TAB}$NOW${TAB}[^${TAB}]*${TAB}review and merge the archive MR${TAB}https://git.invalid/acme/app/pull/12${TAB}docs: archive 7-add-ping\$" "$HF" && ok || bad "row: $(cat "$HF")"
run 'ATTN_WRITE=1; attn_archive_mr 7-add-ping javascript:alert\(1\)'
grep -q "^archive-review${TAB}7-add-ping${TAB}.*${TAB}-${TAB}docs: archive 7-add-ping\$" "$HF" && ok || bad "a non-https url kept: $(cat "$HF")"
run 'ATTN_WRITE=1; attn_archive_mr 7-add-ping -; attn_archive_mr 8-other https://git.invalid/acme/app/pull/13'
expect_eq "$(grep -c '^archive-review' "$HF")" 2
run "attn_items $PD"; expect_has "archive-review${TAB}8-other${TAB}archive"
name="attn_archive_mr: nothing written without a live tick"
reset
run 'attn_archive_mr 7-add-ping https://git.invalid/acme/app/pull/12'
[ -f "$HF" ] && bad "human.tsv written by a dry run" || ok

name="attn_list and attn_end keep the archive-review rows (the issue list does not know them)"
reset
run 'ATTN_WRITE=1; attn_archive_mr 7-add-ping https://git.invalid/acme/app/pull/12
  printf "1\talice\tregent,regent-needs-human\t2026-11-10T10:00:00Z\tAsk\t2026-11-10T10:00:00Z\t\n" > "$TICK_TMP/list.queue"
  attn_list "$(cat "$TICK_TMP/list.queue")"; ATTN_LISTED=1; TICK_KEY=-; attn_end 10'
grep -q "^needs-human${TAB}1${TAB}" "$HF" && ok || bad "issue row lost: $(cat "$HF")"
grep -q "^archive-review${TAB}7-add-ping${TAB}" "$HF" && ok || bad "row lost: $(cat "$HF")"

# ------------------------------------------------------------------ git fixture: archive MRs, parked lines
# origin.git with master; a project clone $P (already the cwd of run); the base holds ai/changes/c1 and ai/specs/demo.md
G="$T/git"; rm -rf "$G"; mkdir -p "$G"
git init -q --bare "$G/origin.git" 2>/dev/null
git clone -q "$G/origin.git" "$G/seed" 2>/dev/null
( cd "$G/seed" && git config user.email t@t && git config user.name t && git checkout -q -b master 2>/dev/null
  mkdir -p ai/changes/c1 ai/changes/c2 ai/specs && echo p > ai/changes/c1/proposal.md && echo p > ai/changes/c2/proposal.md && echo base > ai/specs/demo.md
  git add -A && git commit -q -m base && git push -q origin master 2>/dev/null )
# the archive branch of c1: adds a block to demo.md; c2's: adds another at the same place (add/add after c1 is merged)
( cd "$G/seed" && git checkout -q -b regent/c1-archive master && echo "c1 block" >> ai/specs/demo.md && git commit -qam c1 && git push -q origin regent/c1-archive 2>/dev/null
  git checkout -q -b regent/c2-archive master && echo "c2 block" >> ai/specs/demo.md && git commit -qam c2 && git push -q origin regent/c2-archive 2>/dev/null
  git checkout -q master && git merge -q --no-edit regent/c1-archive 2>/dev/null && git push -q origin master 2>/dev/null )
rm -rf "$P/.git"; ( cd "$P" && git init -q . && git remote add origin "$G/origin.git" && git fetch -q origin 2>/dev/null && git remote set-head origin master >/dev/null 2>&1 )
mkrows() { printf '#regent-human\t1\t1\t1\t1\n'; for k in "$@"; do printf 'archive-review\t%s\tarchive\t5\tthe archive MR is open\treview and merge the archive MR\thttps://git.invalid/%s\tdocs: archive %s\n' "$k" "$k" "$k"; done; }

name="archive MR that conflicts with the base (add/add on the spec): archive-conflict, counted, to-do names the branch and the file"
reset
mkrows c2 > "$HF"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10'
grep -q "^archive-conflict${TAB}c2${TAB}archive${TAB}5${TAB}the archive MR conflicts with master${TAB}merge origin/master into regent/c2-archive and push (add/add on ai/specs/demo.md" "$HF" && ok || bad "no conflict row: $(cat "$HF")"
run "attn_items $PD"; expect_has "archive-conflict${TAB}c2"

name="archive MR already merged into the base (an ancestor), or a branch that merges clean: stays archive-review"
reset
mkrows c1 > "$HF"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10'
grep -q "^archive-review${TAB}c1${TAB}" "$HF" && ok || bad "row changed: $(cat "$HF")"

name="an archive-conflict row whose conflict is gone turns back into archive-review"
reset
printf '#regent-human\t1\t1\t1\t1\narchive-conflict\tc1\tarchive\t5\tthe archive MR conflicts with master\tmerge it\thttps://git.invalid/c1\tdocs: archive c1\n' > "$HF"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10'
grep -q "^archive-review${TAB}c1${TAB}archive${TAB}5${TAB}the archive MR is open${TAB}review and merge the archive MR" "$HF" && ok || bad "not turned back: $(cat "$HF")"

name="an archive MR closed without merging (its branch gone from origin after a pruning fetch): the row goes"
reset
( cd "$G/seed" && git push -q origin --delete regent/c2-archive 2>/dev/null ); ( cd "$P" && git fetch -q --prune origin 2>/dev/null )
mkrows c2 > "$HF"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10'
grep -q "^archive-" "$HF" && bad "the row stays: $(cat "$HF")" || ok

name="archive.parked: a line whose change is gone from the base (archived by hand) is dropped by a live tick, the others stay"
reset
( cd "$G/seed" && git rm -q -r ai/changes/c1 && git commit -qm "archive c1" && git push -q origin master 2>/dev/null ); ( cd "$P" && git fetch -q --prune origin 2>/dev/null )
printf 'c1\t60\tfailed\tbroke\t1\nc2\t70\tfailed\tbroke too\t2\n' > "$PD/archive.parked"
run 'ATTN_WRITE=1; ATTN_LISTED=1; TICK_KEY=-; attn_end 10'
grep -q '^c1' "$PD/archive.parked" && bad "c1 stays: $(cat "$PD/archive.parked")" || ok
grep -q '^c2' "$PD/archive.parked" && ok || bad "c2 lost: $(cat "$PD/archive.parked")"
name="archive.parked: a dry run (no live tick) keeps every line"
printf 'c1\t60\tfailed\tbroke\t1\n' > "$PD/archive.parked"
run 'attn_end 10'
grep -q '^c1' "$PD/archive.parked" && ok || bad "a dry run dropped a line"

name="_sync_fetch prunes: a branch deleted on origin (a closed archive MR) leaves refs/remotes"
grep -q 'git fetch -q --prune origin' "$HERE/../autopilot/select.sh" && ok || bad "_sync_fetch fetches without --prune"
name="_doctor_tools-style list match and label loops tolerate spaces and globs"
reset
run 'ATTN_WRITE=1; PICK_LABELS="regent-why:rule,*,regent"; attn_prepare needs-human question /dev/null x; printf "%s" "$ATTN_WHY"'
expect_eq "$out" "+regent-why:question -regent-why:rule"

# ------------------------------------------------------------------ a park from before 2.3.0, first seen by the list
printf 'Regent autopilot: `apply` needed tools outside `allowed_tools` in ai/autopilot.conf (denied):\n\nBash: git diff --stat backend/.env.example\nBash: git diff HEAD -- docs\nBash: third one\n\nWiden `allowed_tools`.\n' > "$R/tools2.md"
name="attn_reason: a first line that ends with a colon takes the first two items of the list after it"
run "attn_reason $R/tools2.md"
expect_eq "$out" "apply needed tools outside allowed_tools in ai/autopilot.conf (denied): Bash: git diff --stat backend/.env.example; Bash: git diff HEAD -- docs"
run "attn_clean \"\$(attn_reason $R/tools2.md)\" | wc -c | tr -d ' '"
[ "$out" -le 161 ] && ok || bad "longer than 160 bytes: $out"
run "attn_reason $R/tools.md"; expect_has "(denied): Bash(rm -rf x)"
run "attn_reason $R/plain.md"; expect_eq "$out" "Something plain went wrong."

name="attn_list: a needs-human issue the file does not know (parked before 2.3.0) gets the reason and the to-do from its report"
reset
run 'ATTN_WRITE=1; _wt_report() { echo "'"$R"'/tools2.md"; }
  printf "1\talice\tregent,regent-needs-human\t2026-11-10T10:00:00Z\tOld park\t2026-11-10T10:00:00Z\t\n" > "$TICK_TMP/list.queue"
  attn_list "$(cat "$TICK_TMP/list.queue")"'
grep -q "^needs-human${TAB}1${TAB}-${TAB}[0-9]*${TAB}apply needed tools outside allowed_tools in ai/autopilot.conf (denied): Bash: git diff --stat backend/.env.example; Bash: git diff HEAD" "$HF" && ok || bad "reason: $(cat "$HF")"
grep -q "${TAB}add the denied tools to allowed_tools in .*, then remove .regent-needs-human.${TAB}" "$HF" && ok || bad "todo: $(cat "$HF")"
echo "autopilot-attention.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
