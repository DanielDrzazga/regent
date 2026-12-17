# regent-version.sh — the plugin version of a tree, and the comparison of two versions (no process of its own).
#
# The board and its home page are written by whichever plugin version runs a session's hooks; two checkouts or cache
# directories of different versions can write the same board. dashboard.sh records who wrote last in <board>/.writer
# (`<version><TAB><root>`) and refuses to overwrite the work of a newer one (scripts/dashboard.sh, board_newer).
#
# regent_version <plugin root>   the "version" of <root>/.claude-plugin/plugin.json (the first one in the file);
#                                empty output, exit 1 when there is none
# ver_lt <a> <b>                 exit 0 when version a is lower than b: dotted numbers compared field by field (a
#                                missing field is 0), a suffix after a `-` (2.3.0-rc1) lower than the plain version;
#                                an empty or non-numeric version is never lower and never higher (exit 1)
# Source it relative to the caller:  . "$HERE/lib/regent-version.sh"

regent_version() {
  local f="${1:-.}/.claude-plugin/plugin.json" v
  [ -f "$f" ] || return 1
  v=$(grep -o '"version"[[:space:]]*:[[:space:]]*"[^"]*"' "$f" | head -n 1 | sed 's/^.*:[[:space:]]*"\(.*\)"$/\1/')
  [ -n "$v" ] || return 1
  printf '%s\n' "$v"
}

ver_lt() {
  LC_ALL=C awk -v a="$1" -v b="$2" '
    function parse(v, p,   n, i, core, suf) {
      suf = ""
      i = index(v, "-"); if (i > 0) { suf = substr(v, i + 1); v = substr(v, 1, i - 1) }
      if (v !~ /^[0-9]+(\.[0-9]+)*$/) return 0
      n = split(v, p, ".")
      p[0] = n; p["s"] = suf
      return 1
    }
    BEGIN {
      if (!parse(a, x) || !parse(b, y)) exit 1
      n = (x[0] > y[0]) ? x[0] : y[0]
      for (i = 1; i <= n; i++) {
        xi = (i <= x[0]) ? x[i] + 0 : 0; yi = (i <= y[0]) ? y[i] + 0 : 0
        if (xi < yi) exit 0
        if (xi > yi) exit 1
      }
      # equal numbers: a pre-release suffix is lower than none
      if (x["s"] != "" && y["s"] == "") exit 0
      exit 1
    }'
}
