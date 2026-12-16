#!/usr/bin/env bash
# Tests for scripts/lib/regent-version.sh — regent_version and ver_lt.
# Usage: bash scripts/tests/regent-version.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
HERE=$(cd "$(dirname "$0")" && pwd)
LIB="$HERE/../lib/regent-version.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/regent-version-test.XXXXXX")
[ -n "$T" ] && [ -d "$T" ] || { echo "regent-version.test.sh: no temp directory"; exit 1; }
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
name=""

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; }
[ -f "$LIB" ] || { echo "FAIL: $LIB missing"; exit 1; }
. "$LIB"

lt()  { if ver_lt "$1" "$2"; then ok; else bad "ver_lt $1 $2 should be true"; fi; }
nlt() { if ver_lt "$1" "$2"; then bad "ver_lt $1 $2 should be false"; else ok; fi; }

name="ver_lt: dotted numbers field by field"
lt 2.2.0 2.3.0
lt 2.9.0 2.10.0
lt 1.99.99 2.0.0
lt 2.3 2.3.1
nlt 2.3.0 2.3.0
nlt 2.3.0 2.2.9
nlt 2.10.0 2.9.0
nlt 2.3 2.3.0

name="ver_lt: a pre-release suffix is lower than the release, equal numbers otherwise"
lt 2.3.0-rc1 2.3.0
nlt 2.3.0 2.3.0-rc1
lt 2.2.9 2.3.0-rc1

name="ver_lt: an empty or non-numeric version is never lower (a board of unknown origin is not protected from, nor protected)"
nlt "" 2.3.0
nlt 2.3.0 ""
nlt abc 2.3.0
nlt 2.3.0 latest

name="regent_version: the first version line of .claude-plugin/plugin.json"
mkdir -p "$T/r/.claude-plugin"
printf '{\n  "name": "regent",\n  "version": "2.3.1",\n  "userConfig": {"x": {"version": "9.9.9"}}\n}\n' > "$T/r/.claude-plugin/plugin.json"
v=$(regent_version "$T/r"); [ "$v" = 2.3.1 ] && ok || bad "got '$v'"

name="regent_version: a compact one-line plugin.json"
mkdir -p "$T/c/.claude-plugin"; printf '{"name":"regent","version":"4.5.6","x":{"version":"1.1.1"}}\n' > "$T/c/.claude-plugin/plugin.json"
v=$(regent_version "$T/c"); [ "$v" = 4.5.6 ] && ok || bad "got '$v'"

name="regent_version: no tree or no version → empty, exit 1"
v=$(regent_version "$T/none"); rc=$?
{ [ -z "$v" ] && [ "$rc" -eq 1 ]; } && ok || bad "missing tree: '$v' rc=$rc"
mkdir -p "$T/n/.claude-plugin"; printf '{"name":"x"}\n' > "$T/n/.claude-plugin/plugin.json"
v=$(regent_version "$T/n"); rc=$?
{ [ -z "$v" ] && [ "$rc" -eq 1 ]; } && ok || bad "no version key: '$v' rc=$rc"

name="regent_version: this plugin's own tree has a numeric version"
v=$(regent_version "$HERE/../.."); case "$v" in [0-9]*.[0-9]*.[0-9]*) ok ;; *) bad "got '$v'" ;; esac

echo "regent-version.test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
