#!/usr/bin/env bash
# Tests for scripts/pricing-fetch.sh and the price list choice of scripts/usage.sh — a saved page excerpt, no network.
# Usage: bash scripts/tests/pricing.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
# The whole suite runs under a comma-decimal locale when the system has one — the script must not depend on it.
for l in pl_PL.UTF-8 de_DE.UTF-8 pl_PL.utf8 de_DE.utf8; do
  if locale -a 2>/dev/null | grep -qx "$l"; then export LC_ALL=$l; break; fi
done
HERE=$(cd "$(dirname "$0")" && pwd)
FETCH="$HERE/../pricing-fetch.sh"
USAGE="$HERE/../usage.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/pricing-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
name=""
out=""
code=0

ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qF -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qF -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
# owner-only (no group/other bits); NTFS under Git Bash has no such modes — skipped there
private() {
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ok; return ;; esac
  for f in "$@"; do
    m=$(ls -ld "$f" 2>/dev/null | cut -c5-10)
    [ "$m" = ------ ] || { bad "readable by others: $(ls -ld "$f" 2>&1)"; return; }
  done
  ok
}

L="$T/cache/pricing.tsv"
# pricing-fetch.sh quietly does nothing without curl (its documented "offline" path): the fetch cases are skipped
has_curl=0
command -v curl >/dev/null 2>&1 && has_curl=1
needs_curl() { [ $has_curl = 1 ] && return 0; echo "SKIP [$name] no curl — pricing-fetch.sh fetches nothing without it"; return 1; }
fetch() { out=$(REGENT_PRICING_URL="file://$T/page.md" REGENT_PRICING_CACHE="$L" "$BASH" "$FETCH" "$@" 2>&1); code=$?; }
list() { out=$(cat "$L" 2>/dev/null); }
page() { # the layout of platform.claude.com/docs/en/about-claude/pricing.md; $1 = the Opus 5.5 input price
  cat > "$T/page.md" <<EOF
---
title: Pricing
---

## Model pricing

| Model                                     | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |
| :---------------------------------------- | :---------------- | :-------------- | :-------------- | :----------------------- | :------------ |
| Claude Fable 5.2                          | \$8 / MTok         | \$10 / MTok      | \$16 / MTok      | \$0.20 / MTok<sup>1</sup> | \$40 / MTok    |
| Claude Mythos 5.2 ([limited availability](https://example.com/a)) | \$8 / MTok | \$10 / MTok | \$16 / MTok | \$0.20 / MTok<sup>1</sup> | \$40 / MTok |
| Claude Opus 5.5                           | \$$1 / MTok         | \$5 / MTok       | \$8 / MTok       | \$0.20 / MTok<sup>2</sup> | \$20 / MTok    |
| Claude Sonnet 5                           | \$2 / MTok<sup>3</sup> | \$2.50 / MTok | \$4 / MTok       | \$0.20 / MTok             | \$10 / MTok<sup>3</sup> |
| Claude Opus 4 ([retired, except on Google Cloud](https://example.com/b)) | \$15 / MTok | \$18.75 / MTok | \$30 / MTok | \$1.50 / MTok | \$75 / MTok |
| Claude Haiku 5.5 (for prompts up to 100,000 tokens) | \$0.10 / MTok | \$0.125 / MTok | \$0.20 / MTok | \$0.01 / MTok | \$0.50 / MTok |
| Claude Haiku 5.5 (for prompts over 100,000 tokens)  | \$0.50 / MTok | \$0.625 / MTok | \$1 / MTok    | \$0.05 / MTok | \$2.50 / MTok |

## Batch processing

| Model            | Batch input | Batch output |
| :--------------- | :---------- | :----------- |
| Claude Opus 5.5  | \$2 / MTok   | \$10 / MTok   |
EOF
}

name="fetch: the Model pricing table becomes the shipped list's format"
if needs_curl; then
page 4; fetch
expect_code 0; [ -z "$out" ] && ok || bad "printed output"
list
expect_has "$(printf 'claude-opus-5-5\t4\t20\t5\t8\t0.20')"
expect_has "$(printf 'claude-mythos-5-2\t8\t40\t10\t16\t0.20')"
expect_has "$(printf 'claude-sonnet-5\t2\t10\t2.50\t4\t0.20')"
expect_has "$(printf 'claude-opus-4\t15\t75\t18.75\t30\t1.50')"
expect_has "$(printf 'claude-haiku-5-5\t0.10\t0.50\t0.125\t0.20\t0.01')"
expect_not '0.625'
expect_has "$(printf '# as-of\t%s' "$(date -u +%Y-%m-%d)")"
expect_not 'claude-opus-5-5	2	'   # not the batch table
# a model of the shipped list that the excerpt lacks keeps its shipped price
expect_has "$(grep '^claude-haiku-4-5' "$HERE/../pricing.tsv")"
n=$(grep -c '^claude-opus-5-5' "$L" 2>/dev/null)
[ "${n:-0}" -eq 1 ] && ok || bad "claude-opus-5-5 listed ${n:-0} times, expected once"
fi

name="fetch: the cached list is private to the user"
needs_curl && private "$T/cache" "$L"

name="fetch: at most once a day; --force fetches again"
if needs_curl; then
page 9; fetch; list; expect_has "$(printf 'claude-opus-5-5\t4\t')"
fetch --force; list; expect_has "$(printf 'claude-opus-5-5\t9\t')"
fi

name="fetch: a changed layout is rejected whole, the last good list stays"
if needs_curl; then
sed 's/Base input tokens/Input/' "$T/page.md" > "$T/p2" && mv "$T/p2" "$T/page.md"
fetch --force; expect_code 0; list; expect_has "$(printf 'claude-opus-5-5\t9\t')"
page 9; sed 's/\$15 \/ MTok/free/' "$T/page.md" > "$T/p2" && mv "$T/p2" "$T/page.md"
fetch --force; list; expect_has "$(printf 'claude-opus-4\t15\t')"
fi

name="fetch: no network — exit 0, the last good list stays"
if needs_curl; then
out=$(REGENT_PRICING_URL="file://$T/missing.md" REGENT_PRICING_CACHE="$L" "$BASH" "$FETCH" --force 2>&1); code=$?
expect_code 0; list; expect_has "$(printf 'claude-opus-5-5\t9\t')"
fi

name="fetch: REGENT_PRICING_FETCH=0 writes nothing"
page 4; out=$(REGENT_PRICING_FETCH=0 REGENT_PRICING_URL="file://$T/page.md" REGENT_PRICING_CACHE="$T/off/pricing.tsv" "$BASH" "$FETCH" --force 2>&1); code=$?
expect_code 0; [ ! -e "$T/off" ] && ok || bad "wrote $T/off"

name="usage.sh: the fetched list when it is at least as new as the shipped one, else the shipped one"
mkdir -p "$T/p/ai/changes" "$T/trx"
shipped=$(sed -n 's/^# as-of[[:space:]]*//p' "$HERE/../pricing.tsv")
# without curl no list was fetched: a stand-in with today's as-of keeps usage.sh's choice under test
if [ $has_curl = 0 ]; then
  mkdir -p "$T/cache"; sed "s/^# as-of.*/# as-of	$(date -u +%Y-%m-%d)/" "$HERE/../pricing.tsv" > "$L"
fi
u() { out=$(cd "$T/p" && REGENT_PRICING_CACHE="$L" REGENT_TRANSCRIPTS="$T/trx" "$BASH" "$USAGE" --cache "$T/uc" --tsv "$@" 2>&1); code=$?; }
u; expect_has "$(printf 'P\t%s' "$(date -u +%Y-%m-%d)")"
sed "s/^# as-of.*/# as-of	2000-01-01/" "$L" > "$T/old" && mv "$T/old" "$L"
u; expect_has "$(printf 'P\t%s' "$shipped")"
out=$(cd "$T/p" && REGENT_PRICING_FETCH=0 REGENT_PRICING_CACHE="$L" REGENT_TRANSCRIPTS="$T/trx" "$BASH" "$USAGE" --cache "$T/uc" --tsv 2>&1)
expect_has "$(printf 'P\t%s' "$shipped")"
printf 'garbage\n' > "$L"; u; expect_has "$(printf 'P\t%s' "$shipped")"

echo "pricing tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
