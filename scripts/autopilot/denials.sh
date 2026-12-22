#!/usr/bin/env bash
# denials.sh — sourced by scripts/autopilot.sh: which denied tool calls of a session matter for its verdict
# (docs/autopilot.md#denied-calls). A denied call never ran, so nothing here is about what it could have done: the
# question is what the session went without. A read it went without shows in the session's own work; a test, a build or
# a write it went without does not, and the step's result would rest on less than it says.
#
#   denials_serious <result json>   the denied calls (permission_denials) that are not plain reads, as the report lists
#                                   them: "- <tool>: <command | input>"; nothing when every one is a plain read;
#                                   1 when the calls cannot be read (the caller then takes all of them as serious)
#
# A plain read: Read, Grep, Glob, LS, NotebookRead, or a Bash command made only of read-only programs — chains, pipes,
# loops, subshells and $(…) included — that writes no file. Everything else is serious, and so is what the parser does
# not know: an unknown program, a backtick, a here-document, a background job, a function. A read of a secret path
# (.env files but for the templates .env.example, .sample, .template, .dist; .ssh, .aws, .netrc, …) is serious too: a
# person should see that a session tried it.

# shellcheck disable=SC2016
DENIALS_AWK='
  # functions only (insights.sh uses them too): reads(command) and secret(path)
  function word_at(s, set) { return index(" " set " ", " " s " ") > 0 }
  function secret(s,   t) {
    t = s
    gsub(/\.env\.(example|sample|template|dist)/, "", t)
    return t ~ /(^|[\/:=~])\.env($|[.*\/:])/ || t ~ /(^|[\/~=])\.(ssh|aws|kube|docker|netrc|npmrc|git-credentials|gnupg)($|\/)/ ||
           t ~ /\.config\/(regent|gh|gcloud|glab-cli)($|\/)/
  }
  # one simple command, its words in w[1..n]: 1 when it only reads
  function plain(w, n,   i, p, a, ops) {
    i = 1
    for (;;) {
      while (i <= n && word_at(w[i], "! if then else elif do while until { time command")) i++
      if (i <= n && w[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { i++; continue }
      break
    }
    if (i > n) return 1
    p = w[i]
    if (p ~ /^(\/usr)?\/bin\/[a-z]+$/) sub(/^.*\//, "", p)
    if (word_at(p, "done fi }")) return i == n
    if (p == "for") return w[i + 2] == "in"
    if (p == "export") { for (i++; i <= n; i++) if (w[i] !~ /^[A-Za-z_][A-Za-z0-9_]*(=|$)/) return 0; return 1 }
    if (p == "timeout" && w[i + 1] ~ /^[0-9]+[smh]?$/) return rest(w, i + 2, n)
    if (p == "xargs") {
      for (i++; i <= n && w[i] ~ /^-/; i++) if (w[i] ~ /^-[nPIL]$/) i++
      return i > n || rest(w, i, n)
    }
    if (p == "git") return git_reads(w, i + 1, n)
    if (p == "find") { for (i++; i <= n; i++) if (w[i] ~ /^-(exec|execdir|ok|okdir|delete|fprint|fprint0|fprintf|fls)$/) return 0; return 1 }
    if (p == "sort") { for (i++; i <= n; i++) if (w[i] ~ /^(-[a-zA-Z]*o|--output)/) return 0; return 1 }
    if (p == "sed") {
      for (i++; i <= n; i++) if (w[i] ~ /^(-[nErsuz]*i|--in-place)/ || w[i] ~ /(^|[;{\/0-9$ ])[gpI0-9]*[wW][ \t]+[^ \t]/ || w[i] ~ /\/[gpI0-9]*e$/) return 0
      return 1
    }
    if (p == "awk") {
      for (i++; i <= n; i++) { a = w[i]; gsub(/>=?[ ]*[0-9]/, "", a); gsub(/[|][|]/, "", a); if (a ~ /[|>]|system|getline/ || a == "-i") return 0 }
      return 1
    }
    if (p == "rg") { for (i++; i <= n; i++) if (w[i] ~ /^--pre/) return 0; return 1 }
    if (p == "uniq") { for (i++; i <= n; i++) if (w[i] !~ /^-/) ops++; return ops < 2 }
    return word_at(p, "cd pushd popd cat head tail ls wc grep egrep fgrep cut tr nl tac rev column fold paste join comm cmp diff echo printf pwd test [ [[ true false : exit read basename dirname realpath readlink stat file du df date which type jq seq od hexdump md5sum sha256sum shasum cksum less more")
  }
  function rest(w, i, n,   v, k) { split("", v); k = 0; for (; i <= n; i++) v[++k] = w[i]; return k > 0 && plain(v, k) }
  function git_reads(w, i, n,   c, k, a) {
    for (; i <= n && w[i] ~ /^-/; i++) {
      if (w[i] == "-C") { i++; continue }
      if (!word_at(w[i], "--no-pager -P --no-optional-locks")) return 0
    }
    c = w[i]
    for (k = i + 1; k <= n; k++) if (w[k] ~ /^(--output|--ext-diff|--textconv|-O|--open-files)/) return 0
    a = w[i + 1]
    if (word_at(c, "status diff log show merge-base rev-parse rev-list ls-files ls-tree ls-remote blame grep describe shortlog cat-file name-rev for-each-ref show-ref diff-tree diff-index check-ignore")) return 1
    if (c == "branch") { for (k = i + 1; k <= n; k++) if (w[k] !~ /^(--show-current|--list|-a|-r|-v|-vv|-l|--all|--contains=.*|--format=.*|--sort=.*)$/) return 0; return 1 }
    if (c == "remote") return i == n || (a == "-v" && i + 1 == n) || a == "get-url" || a == "show"
    if (c == "config") return a ~ /^(--get|--get-all|--get-regexp|--list|-l)$/
    if (c == "stash" || c == "worktree") return a == "list"
    if (c == "tag") return i == n || a == "-l" || a == "--list"
    return 0
  }
  function add_word() {
    if (!HAS) return 1
    HAS = 0
    if (secret(CUR)) return 0
    if (REDIR != "") {
      if (REDIR == ">" && CUR != "/dev/null") return 0
      if (REDIR == "&" && CUR !~ /^[0-9-]$/) return 0
      REDIR = ""; CUR = ""; return 1
    }
    W[LEVEL, ++N[LEVEL]] = CUR; CUR = ""
    return 1
  }
  function end_command(   v, i, k) {
    if (!add_word() || REDIR != "") return 0
    split("", v); k = N[LEVEL]
    for (i = 1; i <= k; i++) v[i] = W[LEVEL, i]
    N[LEVEL] = 0
    return k == 0 || plain(v, k)
  }
  # a $(…) or (…): parsed on a level of its own, the word around it kept
  function nested(   cur, has, redir, ok) {
    cur = CUR; has = HAS; redir = REDIR
    CUR = ""; HAS = 0; REDIR = ""; LEVEL++; N[LEVEL] = 0
    ok = list(1)
    LEVEL--; CUR = cur; HAS = has; REDIR = redir
    return ok
  }
  # the command list from POS to the end, or to the closing parenthesis (inner = 1): 1 when all of it only reads
  function list(inner,   c, d, e) {
    while (POS <= LEN) {
      c = substr(S, POS, 1); d = substr(S, POS + 1, 1); POS++
      if (c == "\047") {
        e = index(substr(S, POS), "\047"); if (!e) return 0
        CUR = CUR substr(S, POS, e - 1); HAS = 1; POS += e
      } else if (c == "\"") {
        HAS = 1
        for (;;) {
          if (POS > LEN) return 0
          c = substr(S, POS, 1); d = substr(S, POS + 1, 1); POS++
          if (c == "\"") break
          if (c == "`") return 0
          if (c == "\\") { CUR = CUR c d; POS++; continue }
          if (c == "$" && d == "(") { POS++; if (!nested()) return 0; CUR = CUR "$()"; continue }
          CUR = CUR c
        }
      } else if (c == "\\") { POS++; if (d != "\001") { CUR = CUR c d; HAS = 1 } }
      else if (c == "`") return 0
      else if (c == "$" && d == "(") { POS++; if (!nested()) return 0; CUR = CUR "$()"; HAS = 1 }
      else if (c == "#" && !HAS) { e = index(substr(S, POS), "\001"); if (!e) POS = LEN + 1; else POS += e - 1 }
      else if (c == " " || c == "\t") { if (!add_word()) return 0 }
      else if (c == ";" || c == "\001") { if (c == ";" && d == ";") return 0; if (!end_command()) return 0 }
      else if (c == "|") { if (d == "|" || d == "&") POS++; if (!end_command()) return 0 }
      else if (c == "&" && d == "&") { POS++; if (!end_command()) return 0 }
      else if (c == "&" && d == ">") { POS++; if (!add_word()) return 0; REDIR = ">" }
      else if (c == "&") return 0
      else if (c == "(") { if (HAS || N[LEVEL] > 0 || REDIR != "") return 0; if (!nested()) return 0 }
      else if (c == ")") return inner && end_command()
      else if (c == ">" || c == "<") {
        if (HAS && CUR ~ /^[0-9]$/) { HAS = 0; CUR = "" }
        if (!add_word() || REDIR != "") return 0
        if (c == "<") { if (d == "<" || d == "(" || d == ">" || d == "&") return 0; REDIR = "<" }
        else if (d == "&") { POS++; REDIR = "&" }
        else { if (d == ">" || d == "|") POS++; REDIR = ">" }
      } else { CUR = CUR c; HAS = 1 }
    }
    return !inner && end_command()
  }
  function reads(s) { S = s; LEN = length(s); POS = 1; LEVEL = 0; split("", N); split("", W); CUR = ""; HAS = 0; REDIR = ""; return list(0) }
'

denials_serious() {
  local calls
  calls=$(printf '%s' "$1" | jq -r '(.permission_denials // [])[]
      | (.tool_name // "?") as $n | (.tool_input // {}) as $i
      | (if $n == "Bash" then ($i.command // "") elif ($n | IN("Read", "Grep", "Glob", "LS", "NotebookRead"))
         then ([$i.file_path, $i.notebook_path, $i.path, $i.glob] | map(strings) | join(" /")) else ($i.command // ($i | tostring)) end) as $a
      | "\($n)\t\($a | gsub("\r"; "") | gsub("\n"; "\u0001"))"') || return 1
  [ -n "$calls" ] || return 1
  printf '%s\n' "$calls" | LC_ALL=C awk -F '\t' "$DENIALS_AWK"'
  {
    tool = $1; arg = substr($0, length($1) + 2)
    if (tool == "Bash") ok = reads(arg)
    else ok = word_at(tool, "Read Grep Glob LS NotebookRead") && !secret(arg)
    if (!ok) { gsub(/\001/, "\n", arg); print "- " tool ": " arg }
  }'
}
