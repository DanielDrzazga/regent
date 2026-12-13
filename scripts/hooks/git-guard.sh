#!/usr/bin/env bash
# git-guard.sh — PreToolUse (Bash) hook for SDD projects: git guardrails enforced deterministically.
#
# Blocks (code 2 — Claude Code stops the call and shows the agent the stderr message):
#   git add|stage . | ./ | .. | ../ | :/ | * | -A | --all | -u  — staging everything pulls foreign changes into
#                                           the change's commit (a subdirectory such as src/. is a scope, allowed)
#   git commit -a | --all | . | .. | :/ | * — the same, through the back door
#   --no-verify (and its abbreviation --no-veri…), git commit -n — skips pre-commit hooks, i.e. the test gate
#   git -c core.hooksPath… | --config-env=core.hooksPath=… | git config core.hooksPath <value>
#                                           — swaps the hooks directory: same as --no-verify
# git is matched by name or by path (/usr/bin/git) and after global options (-C dir, -c k=v, --no-pager,
# --git-dir=…). A single-word quoted argument counts as the word itself ("." is .); in git commit,
# -n hidden behind an option that takes an argument is that argument (-uno, -mn), not --no-verify.
#   git push --force | -f | +refspec anywhere; --force-with-lease | --force-if-includes to the default branch
#                                           (main, master, origin/HEAD's branch; no refspec → the current branch);
#                                           a push to the default branch, unless .claude/regent.conf has
#                                           protect_default_branch=off — it skips the MR
#   AI attribution in git commit | merge, gh pr create | edit | merge — Co-Authored-By with Claude/Anthropic,
#                                           "Generated with [Claude", noreply@anthropic.com, a
#                                           claude.ai/code/session link (drift symptom; the repo does not mark AI work)
#
# Registration: the plugin's hooks/hooks.json. Scope: SDD project (<SDD directory>/docs/ in the project root,
# ${CLAUDE_PROJECT_DIR} or the current directory; the SDD directory is dir in .claude/regent.conf, ai by default) — outside
# it the hook lets everything through. GIT_GUARD_FORCE=1 enforces the guardrails without it too (e.g. the plugin's
# own repo).
# Input: hook JSON on stdin; only the tool_input.command field is checked.
#
# Command vs data: each line is a separate command (`\` at the end of a line joins them). Data,
# not checked: quoted text (multi-line too), a comment from `#` at the start of a word, heredoc
# body (<<WORD, <<'WORD', <<"WORD", <<-WORD) up to the closing line; `<<<` is not a heredoc.
# An unclosed quote or heredoc stays in the text — a false block beats letting it through.
# Exception: AI attribution is checked in the whole text, data included, because the commit
# message and PR description are data; the command itself (commit, merge, gh pr) — without it.
# The hook catches drift, not deliberate bypass. Out of scope, these pass: a command run through
# another program (bash -c "…", sh -c, eval "…", xargs git add, a git alias), a config key quoted
# together with other text, a message from a file (git commit -F file). Known false block: a commit
# message that is a lone pathspec word (git commit -m .).

set -u

PDIR=${CLAUDE_PROJECT_DIR:-$PWD}
case "$0" in */*) _here=${0%/*} ;; *) _here=. ;; esac
# conf_value / conf_dir [<project root>]; the library missing (broken install) → no settings: every key reads empty,
# the SDD directory is ai, so the defaults hold (protect_default_branch on) and every block still fires.
if [ -f "$_here/../lib/regent-conf.sh" ]; then
  # shellcheck source=../lib/regent-conf.sh
  . "$_here/../lib/regent-conf.sh"
else
  conf_value() { return 0; }
  conf_dir() { echo ai; }
fi
[ -d "$PDIR/$(conf_dir "$PDIR" 2>/dev/null)/docs" ] || [ "${GIT_GUARD_FORCE:-}" = 1 ] || exit 0

# Extracts the value of the first "command" key from the JSON (no jq/python — portable);
# JSON \n and \t become a newline and a tab.
extract() {
  awk '
    { s = s $0 "\n" }
    END {
      i = index(s, "\"command\"")
      if (!i) exit
      s = substr(s, i + 9)
      sub(/^[ \t\r\n]*:[ \t\r\n]*"/, "", s)
      esc = 0; n = length(s)
      for (j = 1; j <= n; j++) {
        c = substr(s, j, 1)
        if (esc) { printf "%s", (c == "n") ? "\n" : (c == "t") ? "\t" : (c == "r") ? "" : c; esc = 0; continue }
        if (c == "\\") { esc = 1; continue }
        if (c == "\"") break
        printf "%s", c
      }
      print ""
    }'
}

# Keeps only what the shell executes (see header: command vs data).
# States: N — command, S — '…', D — "…"; hc > 0 — body lines of heredoc no. hc.
commands_only() {
  awk '
    # A quoted single word that is not an option stays (git add "." is git add .); other quoted text is data.
    function qend() { st = "N"; if (qb != "" && qb !~ /[ \t\n]/ && substr(qb, 1, 1) != "-") printf "%s", qb }
    { L[NR] = $0 }
    END {
      st = "N"; nh = 0; hc = 0
      for (r = 1; r <= NR; r++) {
        line = L[r]
        if (hc) {
          t = line
          if (hs[hc]) sub(/^\t+/, "", t)
          if (t == hd[hc] && ++hc > nh) { hc = 0; nh = 0 }
          continue
        }
        n = length(line); cont = 0
        for (j = 1; j <= n; j++) {
          c = substr(line, j, 1)
          if (st == "S") { if (c == "\047") qend(); else qb = qb c; continue }
          if (st == "D") { if (c == "\\") qb = qb substr(line, ++j, 1); else if (c == "\"") qend(); else qb = qb c; continue }
          if (c == "\\") { if (j == n) cont = 1; else printf "%s", substr(line, ++j, 1); continue }
          if (c == "\047" || c == "\"") { st = (c == "\"") ? "D" : "S"; sr = r; sc = j; qb = ""; continue }
          if (c == "#" && (j == 1 || index(" \t;&|()", substr(line, j - 1, 1)))) break
          if (substr(line, j, 3) == "<<<") { printf "<<<"; j += 2; continue }
          if (substr(line, j, 2) == "<<") {
            k = j + 2; strip = 0; w = ""
            if (substr(line, k, 1) == "-") { strip = 1; k++ }
            while (k <= n && index(" \t", substr(line, k, 1))) k++
            q = substr(line, k, 1)
            if (q == "\047" || q == "\"") {
              e = index(substr(line, k + 1), q)
              if (e) { w = substr(line, k + 1, e - 1); k += e + 1 }
            } else {
              while (k <= n && substr(line, k, 1) ~ /[A-Za-z0-9_]/) { w = w substr(line, k, 1); k++ }
            }
            # Identifier word only: $((1<<2)) is not a heredoc.
            if (w ~ /^[A-Za-z_][A-Za-z0-9_]*$/) { hd[++nh] = w; hs[nh] = strip; printf "<<%s", w; j = k - 1; continue }
          }
          printf "%s", c
        }
        if (st != "N") { qb = qb "\n"; continue }
        if (cont) continue
        print ""
        if (nh) { hc = 1; hr = r + 1 }
      }
      if (st != "N") {
        printf "%s\n", substr(L[sr], sc)
        for (r = sr + 1; r <= NR; r++) print L[r]
      } else if (hc) {
        for (r = hr; r <= NR; r++) print L[r]
      }
    }'
}

raw=$(extract)
cmd=$(printf '%s\n' "$raw" | commands_only)

[ -n "$cmd" ] || exit 0

block() {
  echo "SDD git-guard: $1" >&2
  echo "Instead: $2" >&2
  exit 2
}

# git by name or path, with global options: -C <dir>, -c <key=value>, --git-dir <dir>, --no-pager, …
GITBIN='(^|[;&|(`[:space:]])([^[:space:];&|()`]*/)?git'
GIT="${GITBIN}([[:space:]]+(-[Cc][[:space:]]+[^[:space:]]+|--(git-dir|work-tree|namespace|exec-path|super-prefix)[[:space:]]+[^[:space:]]+|-[^[:space:]]+))*[[:space:]]+"
# A pathspec that means the whole tree: . ./ .. ../ :/ *
ALL_PATHS='\.{1,2}/?|:/|\*'

if printf '%s\n' "$cmd" | grep -qE "${GIT}(add|stage)[[:space:]]+([^;&|]*[[:space:]])?(${ALL_PATHS}|-[A-Za-z]*[Au][A-Za-z]*|--all|--update)([[:space:];&|)]|$)"; then
  block "git add of everything (. / ./ / .. / :/ / * / -A / --all / -u) pulls files outside the change into the commit." \
        "git add with a list of specific files from the report (e.g. git add src/a.ts tests/a.test.ts)."
fi
# Before -n only flags without an argument: in -uno / -mn the n belongs to -u / -m.
if printf '%s\n' "$cmd" | grep -qE "${GIT}commit[[:space:]]+([^;&|]*[[:space:]])?(-[abdefghijklnopqrsvwxyzABDEGHIJKLMNOPQRTUVWXYZ]*n[A-Za-z]*)([[:space:];&|)]|$)"; then
  block "git commit -n is --no-verify: skips pre-commit hooks (the test and lint gate)." \
        "fix the reason the hook fails; a commit without tests breaks the SDD rule."
fi
if printf '%s\n' "$cmd" | grep -qE "${GIT}commit[[:space:]]+([^;&|]*[[:space:]])?(-[A-Za-z]*a[A-Za-z]*|--all|${ALL_PATHS})([[:space:];&|)]|$)"; then
  block "git commit -a / --all / . / :/ commits all modified files." \
        "git add with a list of files, then git commit -m \"…\"."
fi
if printf '%s\n' "$cmd" | grep -qE "${GIT}[^;&|]*--no-veri"; then
  block "--no-verify skips pre-commit hooks (the test and lint gate)." \
        "fix the reason the hook fails; a commit without tests breaks the SDD rule."
fi
# Git config keys are case-insensitive (core.hookspath works the same).
HOOKS_PATH="${GITBIN}[[:space:]]([^;&|]*[[:space:]])?(-c[[:space:]]*|--config-env[=[:space:]][[:space:]]*)core\\.hookspath|${GIT}config[[:space:]]+([^;&|]*[[:space:]])?core\\.hookspath[[:space:]]+[^[:space:];&|]"
if printf '%s\n' "$cmd" | grep -qiE "$HOOKS_PATH"; then
  block "-c core.hooksPath / --config-env=core.hooksPath / git config core.hooksPath swaps the hooks directory, i.e. skips pre-commit like --no-verify." \
        "fix the reason the hook fails; a commit without tests breaks the SDD rule."
fi
# git push. Hard force (--force, -f in a cluster, +refspec) is blocked everywhere. A lease (--force-with-lease,
# --force-if-includes) passes to a change branch — the permission rules decide — and is blocked to the default
# branch (main, master, the branch origin/HEAD names). A non-force push to the default branch is blocked unless
# .claude/regent.conf sets protect_default_branch=off. Target: an explicit refspec's destination, HEAD or no refspec →
# the current branch, --all/--mirror/--branches → every branch. Resolved locally, no network.
DEFAULTS="main master"
current_branch() { git -C "$PDIR" symbolic-ref -q --short HEAD 2>/dev/null; }
FORCE_MSG="rewrites history others may have pulled."
check_push() {
  set -f; set -- $1; set +f
  hard=0; lease=0; npos=0; refs=""; every=0
  while [ $# -gt 0 ]; do
    a=$1; shift
    case "$a" in
      --force) hard=1 ;;
      --force-with-lease|--force-with-lease=*|--force-if-includes) lease=1 ;;
      --all|--mirror|--branches) every=1 ;;
      -o|--push-option|--repo|--receive-pack|--exec) shift ;;
      --*|-o*) ;;
      -*) case "$a" in *f*) hard=1 ;; esac ;;
      *) npos=$((npos + 1)); [ $npos -ge 2 ] && refs="$refs $a" ;;
    esac
  done
  for r in $refs; do case "$r" in +*) hard=1 ;; esac; done
  [ $hard = 0 ] || block "git push --force / -f / +refspec $FORCE_MSG" \
                         "push without force; to update a rebased change branch use --force-with-lease; on the default branch ask the user."
  targets=""
  if [ $every = 1 ]; then targets=$DEFAULTS
  elif [ -z "$refs" ]; then targets=$(current_branch)
  else
    for r in $refs; do
      dst=${r##*:}; dst=${dst#refs/heads/}
      [ "$dst" = HEAD ] && dst=$(current_branch)
      targets="$targets $dst"
    done
  fi
  for t in $targets; do
    case " $DEFAULTS " in *" $t "*)
      [ $lease = 0 ] || block "a force push (--force-with-lease / --force-if-includes) to the default branch ($t) $FORCE_MSG" \
                              "ask the user; the default branch is never rewritten by an agent."
      [ "$(conf_value protect_default_branch "$PDIR")" = off ] ||
        block "git push to the default branch ($t) bypasses the merge request and its review." \
              "push the change branch and open an MR from it (git push -u origin <change-branch>); a project that pushes to $t on purpose sets protect_default_branch=off in .claude/regent.conf." ;;
    esac
  done
}
pushes=$(printf '%s\n' "$cmd" | tr ';&|()' '\n\n\n\n\n' | grep -E "${GIT}push([[:space:]]|\$)")
if [ -n "$pushes" ]; then
  o=$(git -C "$PDIR" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) && DEFAULTS="$DEFAULTS ${o#*/}"
  while IFS= read -r seg; do
    check_push "$(printf '%s\n' "$seg" | awk '{ for (i = 1; i <= NF; i++) if ($i == "push") { for (j = i + 1; j <= NF; j++) printf " %s", $j; exit } }')"
  done <<EOF_PUSH
$pushes
EOF_PUSH
fi
WRITES="${GIT}(commit|merge)([[:space:];&|)]|\$)|(^|[;&|(\`[:space:]])gh[[:space:]]+pr[[:space:]]+(create|edit|merge)([[:space:];&|)]|\$)"
ATTRIBUTION='co-authored-by:.*(claude|anthropic)|generated (with|by) \[?claude|noreply@anthropic\.com|claude\.ai/code/session'
if printf '%s\n' "$cmd" | grep -qE "$WRITES" && printf '%s\n' "$raw" | grep -qiE "$ATTRIBUTION"; then
  block "AI attribution in the commit or PR text (Co-Authored-By with Claude, \"Generated with Claude…\", noreply@anthropic.com, session link)." \
        "remove these lines from the message; commits and PRs do not mark work as written by AI."
fi
exit 0
