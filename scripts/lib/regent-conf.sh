# regent-conf.sh — the one reader of the project's Regent settings, sourced by the scripts (no process of its own).
#
# The project's settings live in .claude/regent.conf (REGENT_CONF, next to the project's .claude/settings.json,
# written by /regent:init). With no file, or no key in it, the user's plugin options (lib/regent-options.sh) are the
# defaults, then the built-in ones. Order for the SDD directory and the artifact language, first non-empty wins:
#   1. REGENT_SDD_DIR / REGENT_LANGUAGE (the user's shell — an escape hatch, e.g. per project with direnv)
#   2. dir / language in .claude/regent.conf     3. the plugin options sdd_dir / language     4. ai / en
# version and protect_default_branch are the project's own: .claude/regent.conf only.
#
# conf_value <key> [<project root>]  prints the key's value from .claude/regent.conf; root defaults to the current
#   directory. Format: key=value lines, # comments and blank lines skipped, spaces around = and key/value trimmed,
#   CRLF tolerated, the first occurrence wins, unknown keys ignored, no file or no key → empty output, exit 0.
# conf_origin <dir|language> [<project root>]  prints where the effective value comes from: env, project, plugin or
#   default; conf_label names it for the status lines and warnings.
# Source it relative to the caller, never the working directory:
#   case "$0" in */*) d=${0%/*} ;; *) d=. ;; esac; . "$d/lib/regent-conf.sh"

REGENT_CONF=.claude/regent.conf
# shellcheck source=regent-options.sh
. "${BASH_SOURCE[0]%/*}/regent-options.sh"

conf_value() { kv_read "${2:-.}/$REGENT_CONF" "$1"; }

# the raw value of dir or language by the order above, and its origin ("<origin> <value>")
_conf_raw() {
  local env key opt v
  case "$1" in
    dir) env=REGENT_SDD_DIR; key=dir; opt=sdd_dir ;;
    language) env=REGENT_LANGUAGE; key=language; opt=language ;;
  esac
  v=${!env:-}; [ -n "$v" ] && { printf 'env %s\n' "$v"; return 0; }
  v=$(conf_value "$key" "${2:-.}"); [ -n "$v" ] && { printf 'project %s\n' "$v"; return 0; }
  v=$(cd "${2:-.}" 2>/dev/null && opt_plugin "$opt"); [ -n "$v" ] && { printf 'plugin %s\n' "$v"; return 0; }
  echo 'default '
}

conf_origin() { _conf_raw "$1" "${2:-.}" | cut -d' ' -f1; }

# conf_label <dir|language> [<project root>]  the origin as the status lines and warnings name it
conf_label() {
  case "$(conf_origin "$1" "${2:-.}"):$1" in
    env:dir) echo REGENT_SDD_DIR ;;  env:language) echo REGENT_LANGUAGE ;;
    project:*) echo "$REGENT_CONF" ;;
    plugin:dir) echo "plugin option sdd_dir" ;;  plugin:language) echo "plugin option language" ;;
    *) echo default ;;
  esac
}

# conf_language [<project root>]  prints the artifact language: a code like pl or pt-BR, else en. The value reaches
# the model's context, so anything else → en, one warning on stderr (never the raw value) and exit 1.
conf_language() {
  _cl=$(_conf_raw language "${1:-.}"); _cl=${_cl#* }
  [ -n "$_cl" ] || { echo en; return 0; }
  if printf '%s\n' "$_cl" | LC_ALL=C grep -Eqx '[a-z]{2}(-[A-Z]{2})?'; then echo "$_cl"; return 0; fi
  echo "regent: $(conf_label language "${1:-.}"): invalid language value — using en (expected a code like pl or pt-BR)" >&2
  echo en; return 1
}

# conf_dir [<project root>]  prints the SDD directory (where docs/, specs/, changes/ and wiki/ live), relative to the
# project root, without a trailing slash; ai by default. Valid = one or more segments of letters, digits, . _ -
# joined by /, no segment . or .. or .git, at most 200 characters (e.g. ai, .ai, docs/sdd); a trailing / is dropped.
# The value reaches the model's context and every script's paths, so anything else → ai, one warning on stderr
# (never the raw value) and exit 1.
conf_dir() {
  _cd=$(_conf_raw dir "${1:-.}"); _cd=${_cd#* }
  _cd=${_cd%/}
  [ -n "$_cd" ] || { echo ai; return 0; }
  if [ ${#_cd} -le 200 ] && printf '%s\n' "$_cd" | LC_ALL=C grep -Eqx '[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*' \
    && ! printf '/%s/\n' "$_cd" | LC_ALL=C grep -Eq '/(\.|\.\.|\.git)/'; then
    echo "$_cd"; return 0
  fi
  echo "regent: $(conf_label dir "${1:-.}"): invalid dir value — using ai (expected a relative path like ai, .ai or docs/sdd)" >&2
  echo ai; return 1
}
