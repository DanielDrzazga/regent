#!/usr/bin/env bash
# audit.sh — the audit log of autopilot sessions: one JSON line per tool call, its summary in the MR
# (docs/autopilot.md#audit-log).
#
# Sourced by scripts/hooks/autopilot-audit.sh (audit_mask only) and by scripts/autopilot.sh after select.sh (not run
# on its own). The hook appends to <worktree>/.autopilot/audit.jsonl (REGENT_AUTOPILOT_AUDIT, exported by step.sh
# session_env); .autopilot/ is in the worktree's exclude, so the log never reaches a commit or a push.
# Line: {"ts", "step", "session_id", "agent", "tool", "input", "ok"} — input is a summary, masked and cut to 300
# characters: the file path (relative to the worktree) for file tools, the command for Bash, the subagent type for
# Task/Agent, else the pattern, path, URL, skill or query; ok is false for a PostToolUseFailure call.
#
# Functions:
#   audit_mask                 stdin → stdout: values that look like secrets become *** — an Authorization or
#                              Proxy-Authorization header's credential, `Bearer <x>`, a header whose name holds
#                              token/key/secret, `<name>=<value>` whose name holds token, secret, password, passwd,
#                              key, auth or credential (also `?token=` in a URL), known token prefixes (ghp_, gho_,
#                              ghu_, ghs_, ghr_, github_pat_, glpat-, xox?-, sk-), and a run of ≥ 24 base64/hex
#                              characters after `=` or `:`. Best effort: a secret in another shape stays
#   audit_summary <log>        the summary (markdown): sessions per step, tool calls per tool, distinct Bash commands
#                              (first word, environment assignments skipped, + count), files written
#   audit_block <log> <key> [<sha256> <bytes> <lines>]  the collapsed `<details>` "What autopilot ran" block for the
#                              MR description; with a checksum (audit_record) also the line `Log: sha256 `<hex>` over
#                              <bytes> bytes (<n> lines) · check it on <host>: `autopilot.sh audit verify <key>``
#   audit_last_bash <log> [n]  the last n (default 10) Bash commands as a fenced block; nothing when there are none
#   audit_live <key>           the path of the issue's live log in this host's worktree (empty when none)
#   audit_stored <key>         the path of the issue's stored copy <autopilot home>/audit/<project>-<checksum>/<key>.jsonl
#   audit_store <key>          copies the live log to the stored copy (temp file + mv); 0 also when there is no log.
#                              The stored copy only grows: one that is not a prefix of the live log (the sha256 of the
#                              live log's first <stored size> bytes differs — an issue started again, a worktree made by
#                              hand) is kept as <key>.<epoch>.jsonl first, and its .sums lines are rewritten to name it
#                              (temp file + mv); without a sha256 tool the copy is replaced as before E16
#   audit_record <key> <branch> <draft|ready|archive>  after audit_store at an MR the runner opens or updates
#                              (select.sh _audit_mr): one line in <key>.sums beside the stored copy — epoch <TAB> sha256
#                              <TAB> bytes <TAB> lines <TAB> file (the stored copy's name) <TAB> branch <TAB> mode; sets
#                              AUDIT_SHA AUDIT_BYTES AUDIT_LINES (empty, and a WARN, without a sha256 tool)
#   audit_verify <key> [<sha256>]  `autopilot.sh audit verify`: without a checksum the newest .sums line's branch, the
#                              MR's description (tracker mr-body; Trello, Jira — no MRs: exit 2) and its `Log: sha256`
#                              line; then the checksum's .sums line, the sha256 of the first <bytes> bytes of its file (OK, plus `INFO
#                              the log has grown by <m> lines`), and — the MR read — its block's summary against
#                              audit_summary of those bytes (CRLF and trailing blanks normalized).
#                              0 every check OK · 1 a MISMATCH, no log or no record · 2 usage, config or tracker error
#   _sha256 <file|->           the SHA-256 hex of the file or stdin with the first tool on PATH that works (it hashes ""
#                              right): sha256sum, `shasum -a 256` (macOS), `openssl dgst -sha256 -r`; the first word of
#                              its output. None → nothing, return 1. _sha256_tool prints that tool's name (doctor)
#   cmd_audit <key> | verify <key> [<sha256>]  `autopilot.sh audit …`: the summary from the live log, else the stored
#                              copy (0 printed · 1 no log · 2 usage); `verify` → audit_verify
# Environment: WT (step.sh worktree_path), AP_HOME, project_dir, _wt_change, trk (autopilot.sh, select.sh).
# A checksum is not a signature (docs/autopilot.md#audit-log): it shows that the MR's line, the stored log and .sums
# agree, not who wrote them — anyone who can write the autopilot home can rewrite all three.

AUDIT_LOG_NAME=audit.jsonl
unset AUDIT_SHA_TOOL   # _sha256_pick's cache: this process's own

audit_mask() {
  LC_ALL=C sed -E \
    -e 's/([Pp]roxy-)?([Aa]uthorization[[:space:]]*:[[:space:]]*)([A-Za-z]+[[:space:]]+)?[^[:space:]"'\'']+/\1\2\3***/g' \
    -e 's/([Bb]earer[[:space:]]+)[^*[:space:]"'\''][^[:space:]"'\'']*/\1***/g' \
    -e 's/([A-Za-z0-9_-]*([Tt][Oo][Kk][Ee][Nn]|[Kk][Ee][Yy]|[Ss][Ee][Cc][Rr][Ee][Tt])[A-Za-z0-9_-]*[[:space:]]*:[[:space:]]*)[^*[:space:]"'\''][^[:space:]"'\'']*/\1***/g' \
    -e 's/([A-Za-z0-9_.-]*([Tt][Oo][Kk][Ee][Nn]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd]|[Kk][Ee][Yy]|[Aa][Uu][Tt][Hh]|[Cc][Rr][Ee][Dd][Ee][Nn][Tt][Ii][Aa][Ll])[A-Za-z0-9_.-]*=)("[^"]*"|'\''[^'\'']*'\''|[^[:space:]&"'\'';]+)/\1***/g' \
    -e 's/(^|[^A-Za-z0-9_-])(gh[pousr]_|github_pat_|glpat-|xox[abprs]-|sk-)[A-Za-z0-9_-]{16,}/\1\2***/g' \
    -e 's/([=:])([[:space:]]*)[A-Za-z0-9+_-]{24,}={0,2}/\1\2***/g'
}

# _audit_records <log>: the valid JSON lines as one array (a torn line is skipped)
_audit_records() { jq -Rn '[inputs | fromjson? | select(type == "object")]' "$1" 2>/dev/null || echo '[]'; }

audit_summary() {
  [ -s "$1" ] || { echo "No tool calls recorded."; return 0; }
  _audit_records "$1" | jq -r '
    def counts: group_by(.) | map({k: .[0], n: length}) | sort_by(-.n, .k);
    def first_word: [splits("[ \t\n]+") | select(. != "" and (test("^[A-Za-z_][A-Za-z0-9_]*=") | not))][0] // "";
    . as $a
    | ($a | map(.session_id) | unique | length) as $s
    | ($a | group_by(.step) | map("\(.[0].step // "-") \(map(.session_id) | unique | length)") | join(", ")) as $steps
    | ($a | map(select(.ok == false)) | length) as $failed
    | ($a | map(.tool) | counts | map("\(.k) \(.n)") | join(", ")) as $tools
    | ($a | map(select(.tool == "Bash") | .input | first_word) | map(select(. != "")) | counts
        | map("`\(.k)` \(.n)") | join(", ")) as $bash
    | ($a | map(select(.tool | test("^(Write|Edit|MultiEdit|NotebookEdit)$")) | .input) | map(select(. != "")) | unique) as $files
    | if ($a | length) == 0 then "No tool calls recorded." else
      "- **Sessions:** \($s) (\($steps)) · **tool calls:** \($a | length)\(if $failed > 0 then " (\($failed) failed)" else "" end)",
      "- **Tool calls per tool:** \($tools)",
      "- **Bash commands (first word):** \(if $bash == "" then "none" else $bash end)",
      "- **Files written:** \(if ($files | length) == 0 then "none" else
          ($files[0:50] | map("`\(.)`") | join(", ")) + (if ($files | length) > 50 then " … and \(($files | length) - 50) more" else "" end) end)"
      end'
}

audit_block() {
  printf '<details>\n<summary>What autopilot ran</summary>\n\n%s\n\nThe full log stays on %s: `autopilot.sh audit %s`.\n\n' \
    "$(audit_summary "$1")" "${AP_HOST:-the runner}" "$2"
  [ -z "${3:-}" ] || printf 'Log: sha256 `%s` over %s bytes (%s lines) · check it on %s: `autopilot.sh audit verify %s`\n\n' \
    "$3" "$4" "$5" "${AP_HOST:-the runner}" "$2"
  printf '</details>\n'
}

audit_last_bash() {
  local n=${2:-10} cmds
  [ -s "$1" ] || return 0
  cmds=$(_audit_records "$1" | jq -r --argjson n "$n" '
    map(select(.tool == "Bash") | .input | gsub("\n"; " ") | gsub("```"; "'"'''"'")) | .[-$n:] | .[]')
  [ -n "$cmds" ] || return 0
  printf 'Last Bash commands (audit log):\n\n```text\n%s\n```\n' "$cmds"
}

_audit_key() { printf '%s' "$1" | sed 's/[^A-Za-z0-9._-]/_/g'; }

audit_live() {
  local c
  c=$(_wt_change "$1")
  [ -n "$c" ] && [ -f "$(project_dir)/wt/$c/.autopilot/$AUDIT_LOG_NAME" ] && echo "$(project_dir)/wt/$c/.autopilot/$AUDIT_LOG_NAME"
  return 0
}

audit_stored() { echo "$AP_HOME/audit/$(basename "$(project_dir)")/$(_audit_key "$1").jsonl"; }

audit_store() {
  local src="$WT/.autopilot/$AUDIT_LOG_NAME" dst
  [ -f "$src" ] || return 0
  dst=$(audit_stored "$1")
  if mkdir -p "$(dirname "$dst")" && { [ ! -f "$dst" ] || _audit_keep "$1" "$src" "$dst"; } \
     && cp "$src" "$dst.tmp.$$" && mv "$dst.tmp.$$" "$dst"; then return 0; fi
  echo "WARN the audit log was not stored in $dst"
  return 0
}

# --- the checksum (docs/autopilot.md#audit-log) ----------------------------------------------------------------
AUDIT_SHA_EMPTY=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855

# _sha256_with <tool> <file|->: the tool's hex, nothing when its output is no SHA-256
_sha256_with() {
  local out=""
  case "$1" in
    sha256sum) out=$(sha256sum "$2" 2>/dev/null) ;;
    shasum) out=$(shasum -a 256 "$2" 2>/dev/null) ;;
    openssl) if [ "$2" = - ]; then out=$(openssl dgst -sha256 -r 2>/dev/null); else out=$(openssl dgst -sha256 -r "$2" 2>/dev/null); fi ;;
  esac
  out=${out%%[[:space:]]*}
  case "$out" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#out}" -eq 64 ] || return 1
  printf '%s\n' "$out"
}

# _sha256_pick: AUDIT_SHA_TOOL = the first of sha256sum, shasum, openssl on PATH that hashes "" right (once per process)
_sha256_pick() {
  local t
  [ -z "${AUDIT_SHA_TOOL+x}" ] || return 0
  AUDIT_SHA_TOOL=""
  for t in sha256sum shasum openssl; do
    command -v "$t" >/dev/null 2>&1 || continue
    [ "$(printf '' | _sha256_with "$t" -)" = "$AUDIT_SHA_EMPTY" ] && { AUDIT_SHA_TOOL=$t; return 0; }
  done
  return 0
}
_sha256_tool() { _sha256_pick; [ -n "$AUDIT_SHA_TOOL" ] && echo "$AUDIT_SHA_TOOL"; }
_sha256() { _sha256_pick; [ -n "$AUDIT_SHA_TOOL" ] && _sha256_with "$AUDIT_SHA_TOOL" "${1:--}"; }

# _audit_sums <key>: the record of the checksums beside the stored copy
_audit_sums() { local f; f=$(audit_stored "$1"); echo "${f%.jsonl}.sums"; }
_audit_size() { wc -c < "$1" | tr -d ' '; }
_audit_lines() { wc -l < "$1" | tr -d ' '; }

# _audit_keep <key> <live> <stored>: a stored copy that is not a prefix of the live log → <key>.<epoch>.jsonl, its
# .sums lines renamed; 0 also when it is a prefix or there is no sha256 tool (then it is replaced, as before E16)
_audit_keep() {
  local h n e kept sums
  _sha256_pick
  h=$(_sha256 "$3") || return 0
  n=$(_audit_size "$3")
  [ "$(head -c "$n" "$2" | _sha256 -)" = "$h" ] && return 0
  e=$(ap_now)
  while [ -e "${3%.jsonl}.$e.jsonl" ]; do e=$((e + 1)); done
  kept="${3%.jsonl}.$e.jsonl"
  mv "$3" "$kept" || return 1
  sums=$(_audit_sums "$1")
  if [ -f "$sums" ]; then
    awk -F '\t' -v OFS='\t' -v f="$(basename "$3")" -v k="$(basename "$kept")" '$5 == f { $5 = k } { print }' "$sums" \
      > "$sums.tmp.$$" && mv "$sums.tmp.$$" "$sums" || { echo "WARN the .sums lines of $kept were not renamed"; return 1; }
  fi
  echo "WARN the stored audit log of $1 is not a prefix of the live log — the old copy kept as $kept"
}

audit_record() {
  local f
  AUDIT_SHA=""; AUDIT_BYTES=""; AUDIT_LINES=""
  f=$(audit_stored "$1")
  [ -f "$f" ] || return 0
  ap_write "the audit checksum of $1" || return 0
  _sha256_pick
  if [ -z "$AUDIT_SHA_TOOL" ]; then
    echo "WARN no sha256 tool (sha256sum, shasum, openssl) — the MR gets no audit checksum"; return 0
  fi
  AUDIT_SHA=$(_sha256 "$f") || { AUDIT_SHA=""; echo "WARN the sha256 of $f failed — the MR gets no audit checksum"; return 0; }
  AUDIT_BYTES=$(_audit_size "$f"); AUDIT_LINES=$(_audit_lines "$f")
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(ap_now)" "$AUDIT_SHA" "$AUDIT_BYTES" "$AUDIT_LINES" "$(basename "$f")" "$2" "$3" \
    >> "$(_audit_sums "$1")" && return 0
  AUDIT_SHA=""
  echo "WARN the audit checksum was not recorded in $(_audit_sums "$1") — the MR gets no audit checksum"
}

# _audit_norm: stdin without CR, trailing blanks, leading and trailing empty lines
_audit_norm() {
  tr -d '\r' | sed 's/[[:space:]]*$//' | awk 'NF { while (b > 0) { print ""; b-- } print; s = 1; next } s { b++ }'
}

audit_verify() {
  local d rc
  [ $# -ge 1 ] && [ $# -le 2 ] && [ -n "$1" ] || usage
  d=$(mktemp -d "${TMPDIR:-/tmp}/autopilot-verify.XXXXXX") || { echo "ERROR no temp directory"; return 2; }
  _audit_verify "$d" "$@"; rc=$?
  rm -rf "$d"
  return "$rc"
}

_audit_verify() {
  local d=$1 key=$2 sha=${3:-} sums line bytes lines file branch path now m rc=0 body=""
  if [ -n "$sha" ]; then
    sha=$(printf '%s' "$sha" | tr 'A-F' 'a-f')
    case "$sha" in *[!0-9a-f]*) usage ;; esac
    [ "${#sha}" -eq 64 ] || usage
  fi
  _sha256_pick
  [ -n "$AUDIT_SHA_TOOL" ] || { echo "ERROR no sha256 tool (sha256sum, shasum, openssl) on PATH"; return 2; }
  sums=$(_audit_sums "$key")
  if [ -z "$sha" ]; then
    config_load || return 2
    tracker_mrs || { echo "ERROR $(tracker_name) has no MR — pass the checksum: autopilot.sh audit verify $key <sha256>"; return 2; }
    [ -s "$sums" ] || { echo "MISMATCH no delivery of issue $key recorded on this host ($sums)"; return 1; }
    branch=$(tail -n 1 "$sums" | cut -f6)
    config_load_env
    trk mr-body "$branch" > "$d/mr.md" || { echo "ERROR tracker mr-body failed for $branch"; return 2; }
    tr -d '\r' < "$d/mr.md" > "$d/mr.txt"
    [ -s "$d/mr.txt" ] || { echo "MISMATCH no MR description of branch $branch"; return 1; }
    sha=$(sed -n 's/^Log: sha256 `\([0-9a-f]\{64\}\)`.*/\1/p' "$d/mr.txt" | head -n 1)
    [ -n "$sha" ] || { echo "MISMATCH the MR of branch $branch has no \`Log: sha256\` line"; return 1; }
    echo "INFO the MR of branch $branch names sha256 $sha"
    body=1
  fi
  line=$(awk -F '\t' -v s="$sha" '$2 == s' "$sums" 2>/dev/null | tail -n 1)
  [ -n "$line" ] || { echo "MISMATCH sha256 $sha was not recorded by a delivery on this host"; return 1; }
  bytes=$(printf '%s\n' "$line" | cut -f3); lines=$(printf '%s\n' "$line" | cut -f4); file=$(printf '%s\n' "$line" | cut -f5)
  path="$(dirname "$sums")/$file"
  [ -f "$path" ] || { echo "MISMATCH sha256 $sha: its log $path is gone"; return 1; }
  head -c "$bytes" "$path" > "$d/log.jsonl"
  if [ "$(_sha256 "$d/log.jsonl")" != "$sha" ]; then
    echo "MISMATCH sha256 $sha: the first $bytes bytes of $path hash differently — the stored log was changed after the delivery"
    return 1
  fi
  echo "OK sha256 $sha = the first $bytes bytes of $path ($lines lines)"
  now=$(_audit_size "$path")
  if [ "$now" -gt "$bytes" ]; then
    m=$(( $(_audit_lines "$path") - lines ))
    echo "INFO the log has grown by $m lines since (later steps)"
  fi
  [ -n "$body" ] || return 0
  awk '/<summary>What autopilot ran<\/summary>/ { on = 1; next } on && /^The full log stays/ { exit } on' "$d/mr.txt" \
    | _audit_norm > "$d/mr.sum"
  audit_summary "$d/log.jsonl" | _audit_norm > "$d/log.sum"
  if cmp -s "$d/mr.sum" "$d/log.sum"; then echo "OK the MR's summary matches the log"
  else
    echo "MISMATCH the MR's summary differs from the log"
    # -U 0, not the default format: BusyBox diff writes only the unified one; its first two lines name the files
    diff -U 0 "$d/mr.sum" "$d/log.sum" | sed -n -e '1,2d' -e 's/^-/  MR:  /p' -e 's/^+/  log: /p'
    rc=1
  fi
  return "$rc"
}

cmd_audit() {
  local key=${1:-} f
  [ "$key" != verify ] || { shift; audit_verify "$@"; return $?; }
  [ $# -eq 1 ] && [ -n "$key" ] || usage
  f=$(audit_live "$key")
  [ -n "$f" ] || { f=$(audit_stored "$key"); [ -f "$f" ] || f=""; }
  [ -n "$f" ] || { echo "no audit log for issue $key (neither a worktree of this host nor $(audit_stored "$key"))"; return 1; }
  echo "audit log: $f"
  audit_summary "$f"
}
