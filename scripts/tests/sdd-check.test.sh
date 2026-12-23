#!/usr/bin/env bash
# Tests for scripts/sdd-check.sh — fixtures in a temp directory, no network.
# Usage: bash scripts/tests/sdd-check.test.sh      (exit code 0 = all green)

set -u
unset $(compgen -e | grep -E '^(EVAL_)?REGENT_')   # the caller's Regent environment never reaches a test
# Tests independent of the user's global git config (e.g. a global .gitignore with ai/changes/).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
HERE=$(cd "$(dirname "$0")" && pwd)
CHECK="$HERE/../sdd-check.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/sdd-check-test.XXXXXX")
export XDG_CONFIG_HOME="$T/xdg"
trap 'rm -rf "$T"' EXIT
P="$T/p"
pass=0
fail=0
name=""
out=""
code=0

# The script runs with THE SAME interpreter as the tests ($BASH) — `/bin/bash test.sh` tests bash 3.2.
run() { out=$(cd "$P" && "$BASH" "$CHECK" "$@" 2>&1); code=$?; }
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL [$name] $1"; printf '%s\n' "$out" | sed 's/^/      /'; }
expect_code() { [ "$code" -eq "$1" ] && ok || bad "exit code $code, expected $1"; }
expect_has()  { printf '%s\n' "$out" | grep -qE -- "$1" && ok || bad "missing from output: $1"; }
expect_not()  { if printf '%s\n' "$out" | grep -qE -- "$1"; then bad "unexpected in output: $1"; else ok; fi; }
g() { git -C "$P" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
C="$P/ai/changes/add-login"

fresh() {
  rm -rf "$P"
  mkdir -p "$P/ai/specs" "$C/specs" "$P/src/auth" "$P/tests"
  cat > "$P/ai/specs/auth.md" <<'EOF'
# Spec: auth

## Requirements

### REQ-001: Password login

**Given** the account exists

**Acceptance Criteria:**
- [ ] AC-1: correct password logs in
- [ ] AC-2: wrong password returns 401

## History

| Date | Change | Type | Description |
|------|--------|-----|------|
EOF
  cat > "$C/proposal.md" <<'EOF'
# Proposal: add-login

## Metadata

| Field | Value |
|-------|-------|
| Type | feature |
| Status | Approved |
EOF
  cat > "$C/specs/auth.md" <<'EOF'
# Spec: auth — Delta for add-login

<!-- REQ-XXX in a comment is not a placeholder
     ### REQ-777: this is only a comment too -->

## ADDED

### REQ-002: Lockout after 5 attempts

**Acceptance Criteria:**
- [ ] AC-1: the fifth failed attempt locks the account
- [ ] AC-2: a locked account gets 423

## MODIFIED

### REQ-001: Password login

**Acceptance Criteria:**
- [ ] AC-1: correct password logs in
- [ ] AC-2: wrong password returns 401 and increments the attempt counter

**Was:** 401 without a counter
**Reason:** the lockout needs a counter

## Notes

```
### REQ-XXX: example in a code block — ignored
```
EOF
  cat > "$C/design.md" <<'EOF'
# Design: add-login

### Affected Files

| Layer | Changes | Files |
|-------|---------|-------|
| Domain | counter | `src/auth/login.ts`, `src/auth/lockout.ts` |
| Tests | tests | tests/ |

## API
EOF
  cat > "$C/tasks.md" <<'EOF'
# Tasks: add-login

## Setup
- [x] T-01: limit config — files: src/auth/config.ts — verification: make check ✅ (commit: 1111111)

## Implementation
- [x] T-02: [BE] attempt counter — REQ-001/AC-1, AC-2 — files: src/auth/login.ts — verification: test REQ-001/AC-2 ✅ (commit: 2222222 · tests: tests/login.test.ts › logs in)
- [ ] T-03: [BE] lockout — REQ-002 — files: src/auth/lockout.ts — verification: tests REQ-002 (after T-02)

---
Total: 3 tasks | Size: S
EOF
  printf 'export const login = () => 1;\n' > "$P/src/auth/login.ts"
  printf 'export const other = 1;\n' > "$P/src/other.ts"
  printf 'it("REQ-001/AC-1", () => { expect(1).toBe(1); expect(2).toBe(2); });\n' > "$P/tests/login.test.ts"
  printf 'it("old", () => { expect(1).toBe(1); });\n' > "$P/tests/old.test.ts"
  git -C "$P" -c init.defaultBranch=main init -q
  g add -A
  g commit -m init
}

# ---------------------------------------------------------------- change
name="change: valid change"; fresh; run change add-login
expect_code 0; expect_has 'RESULT: OK'; expect_has '2/3 done'; expect_not 'REQ-XXX|REQ-777'

# Artifact language (.claude/regent.conf language=pl): the prose is Polish, every structural token stays English —
# the same change in the same layout must give the same result as the English fixture.
name="change: Polish prose, English structural tokens — same result as the English fixture"; fresh
run change add-login; out_en=$out; code_en=$code
cat > "$C/specs/auth.md" <<'EOF'
# Spec: auth — Delta for add-login

<!-- REQ-XXX in a comment is not a placeholder
     ### REQ-777: this is only a comment too -->

## ADDED

### REQ-002: Blokada konta po 5 próbach

**Acceptance Criteria:**
- [ ] AC-1: **Given** cztery nieudane próby **When** piąta próba jest błędna **Then** konto zostaje zablokowane
- [ ] AC-2: **Given** zablokowane konto **When** użytkownik się loguje **Then** dostaje 423

## MODIFIED

### REQ-001: Logowanie hasłem

**Acceptance Criteria:**
- [ ] AC-1: poprawne hasło loguje użytkownika
- [ ] AC-2: błędne hasło zwraca 401 i zwiększa licznik prób

**Was:** 401 bez licznika
**Reason:** blokada potrzebuje licznika

## Notes

```
### REQ-XXX: example in a code block — ignored
```
EOF
cat > "$C/tasks.md" <<'EOF'
# Tasks: add-login

## Setup
- [x] T-01: konfiguracja limitu — files: src/auth/config.ts — verification: make check ✅ (commit: 1111111)

## Implementation
- [x] T-02: [BE] licznik prób — REQ-001/AC-1, AC-2 — files: src/auth/login.ts — verification: test REQ-001/AC-2 ✅ (commit: 2222222 · tests: tests/login.test.ts › loguje użytkownika)
- [ ] T-03: [BE] blokada konta — REQ-002 — files: src/auth/lockout.ts — verification: testy REQ-002 (po T-02)

---
Total: 3 tasks | Size: S
EOF
printf '# Proposal: add-login\n\n## Metadata\n\n| Field | Value |\n|-------|-------|\n| Type | feature |\n| Status | Approved |\n\n### Summary\n\nBlokada konta po pięciu nieudanych próbach logowania.\n' > "$C/proposal.md"
g add -A; g commit -m pl
run change add-login
expect_code "$code_en"; expect_has 'RESULT: OK'; expect_has '2/3 done'
[ "$out" = "$out_en" ] && ok || bad "output differs from the English fixture: $out_en"

name="change: template placeholder"; fresh
printf '\n## ADDED\n\n### REQ-XXX: [Name]\n' >> "$C/specs/auth.md"; run change add-login
expect_code 1; expect_has 'ERROR .*placeholder'
fresh; printf '\n## ADDED\n\n### REQ-004: Real\n\n- [ ] AC-1: [testable criterion]\n' >> "$C/specs/auth.md"; run change add-login
expect_code 1; expect_has 'ERROR .*template placeholder: - \[ \] AC-1: \[testable criterion\]'

name="change: REQ without AC"; fresh
sed -i.bak 's/^## MODIFIED/### REQ-003: Empty\n\n## MODIFIED/' "$C/specs/auth.md"
awk '/^## MODIFIED/ && !d { print "### REQ-003: Empty"; print ""; d = 1 } { print }' "$C/specs/auth.md.bak" > "$C/specs/auth.md"
run change add-login
expect_code 1; expect_has 'ERROR .*REQ-003 without AC'

name="change: AC without a task"; fresh
sed -i.bak 's/REQ-001\/AC-1, AC-2/REQ-001\/AC-2/' "$C/tasks.md"; run change add-login
expect_code 0; expect_has 'WARN .*REQ-001/AC-1 has no task'; expect_has 'RESULT: WARN'

name="change: AC without a checkbox (current format)"; fresh
sed -i.bak 's/^- \[ \] AC-/- AC-/' "$C/specs/auth.md"
sed -i.bak 's/REQ-001\/AC-1, AC-2/REQ-001\/AC-2/' "$C/tasks.md"; run change add-login
expect_not 'without AC'; expect_has 'WARN .*REQ-001/AC-1 has no task'; expect_not 'REQ-001/AC-2 has no task'

name="change: unusual checkbox and no verification"; fresh
printf -- '- [~] T-04: [BE] something — REQ-002\n' >> "$C/tasks.md"; run change add-login
expect_has 'WARN .*unusual checkbox'; expect_has 'WARN .*T-04 without verification:'; expect_has '2/4 done'

name="change: checked-off task without commit trace and tests"; fresh
printf -- '- [x] T-04: [BE] something — REQ-002/AC-1 — verification: test\n' >> "$C/tasks.md"; run change add-login
expect_has 'WARN .*T-04 checked off without a trace'; expect_has 'WARN .*T-04 checked off without a tests: mapping'

name="change: task without REQ outside Setup"; fresh
printf -- '- [ ] T-04: [BE] cleanup — files: x — verification: lint\n' >> "$C/tasks.md"; run change add-login
expect_has 'WARN .*T-04 without a REQ/AC, INV reference'
fresh; printf -- '- [ ] T-04: [BE] cleanup — no REQ: housekeeping — verification: lint\n' >> "$C/tasks.md"; run change add-login
expect_not 'T-04 without a REQ'

name="change: push/MR task"; fresh
printf -- '- [ ] T-04: [BE] Push MR — REQ-002/AC-1 — verification: CI pipeline green\n' >> "$C/tasks.md"; run change add-login
expect_has 'WARN .*T-04 pushes or opens an MR/PR'
fresh; printf -- '- [ ] T-04: [BE] send push notification on promo — REQ-002/AC-1 — verification: test\n' >> "$C/tasks.md"; run change add-login
expect_not 'pushes or opens'

name="change: branch task"; fresh
printf -- '- [ ] T-04: [BE] Create feature branch SHOP-1-login — no REQ: setup — verification: git branch\n' >> "$C/tasks.md"; run change add-login
expect_has 'WARN .*T-04 creates a branch'
fresh; printf -- '- [ ] T-04: [BE] handle a new branch office in the address form — REQ-002/AC-1 — verification: test\n' >> "$C/tasks.md"; run change add-login
expect_not 'creates a branch'

name="change: reference to a nonexistent REQ"; fresh
printf -- '- [ ] T-04: [BE] something — REQ-099 — verification: test\n' >> "$C/tasks.md"; run change add-login
expect_has 'WARN .*nonexistent REQ-099'

name="change: Status with a placeholder"; fresh
sed -i.bak 's/| Status | Approved |/| Status | Draft \/ Approved \/ Rejected |/' "$C/proposal.md"; run change add-login
expect_code 1; expect_has 'ERROR .*Status'

name="change: Status as a line"; fresh
printf '# Proposal\n\nType: feature\nStatus: Draft\n' > "$C/proposal.md"; run change add-login
expect_code 0; expect_has 'Status: Draft'

name="change: bold Status in the table and in a line"; fresh
sed -i.bak 's/| Status | Approved |/| **Status** | **Approved** |/' "$C/proposal.md"; run change add-login
expect_code 0; expect_has 'Status: Approved'
printf '# Proposal\n\n**Type:** feature\n**Status:** `Draft`\n' > "$C/proposal.md"; run change add-login
expect_code 0; expect_has 'Status: Draft'

name="change: refactor without INVARIANTS"; fresh
sed -i.bak 's/| Type | feature |/| Type | refactor |/' "$C/proposal.md"; run change add-login
expect_code 1; expect_has 'ERROR .*refactor without INVARIANTS'

name="change: REMOVED without a reason"; fresh
printf '\n## REMOVED\n\n### REQ-005: Old\n' >> "$C/specs/auth.md"; run change add-login
expect_code 1; expect_has 'ERROR .*REQ-005 in REMOVED without \*\*Reason:\*\*'

name="change: no such change"; fresh; run change does-not-exist
expect_code 1; expect_has 'no change directory'

name="change: refactor with INVARIANTS only"; fresh
sed -i.bak 's/| Type | feature |/| Type | refactor |/' "$C/proposal.md"
printf '# Delta\n\n## INVARIANTS\n\n- **INV-1:** API unchanged\n- **INV-2:** tests without modification\n' > "$C/specs/auth.md"
printf '# Tasks\n\n## Implementation\n- [ ] T-01: [BE] extract a service — INV-1, INV-2 — files: src/auth/login.ts — verification: existing tests green, unchanged\n- [ ] T-02: [BE] cleanup — INV-3 — verification: lint\n' > "$C/tasks.md"
run change add-login
expect_code 0; expect_not 'T-01 without a REQ'; expect_has 'WARN .*T-02 refers to a nonexistent INV-3'
run preflight add-login
expect_code 0; expect_has 'INFO .*delta without REQ \(INVARIANTS only\)'; expect_not 'new main spec'
rm "$P/ai/specs/auth.md"; run postmerge add-login
expect_code 0; expect_not '^ERROR'

name="change: AC marked (unchanged) needs no task"; fresh
sed -i.bak 's/^- \[ \] AC-1: correct password logs in$/- [ ] AC-1: correct password logs in (unchanged)/' "$C/specs/auth.md"
sed -i.bak 's/REQ-001\/AC-1, AC-2/REQ-001\/AC-2/' "$C/tasks.md"
run change add-login
expect_code 0; expect_not 'REQ-001/AC-1 has no task'; expect_has 'RESULT: OK'

name="change: AC range in a task and a #### heading under REQ"; fresh
sed -i.bak 's/REQ-001\/AC-1, AC-2/REQ-001\/AC-1..2/' "$C/tasks.md"
awk '{ print } /^### REQ-002:/ { print ""; print "#### Scenario: lockout" }' "$C/specs/auth.md" > "$C/specs/auth.md.new" && mv "$C/specs/auth.md.new" "$C/specs/auth.md"
run change add-login
expect_code 0; expect_has 'RESULT: OK'; expect_not 'without AC'

# ---------------------------------------------------------------- preflight
name="preflight: valid delta"; fresh; run preflight add-login
expect_code 0; expect_not '^ERROR'

name="preflight: MODIFIED loses an AC"; fresh
grep -v 'increments the attempt counter' "$C/specs/auth.md" > "$C/specs/auth.md.new" && mv "$C/specs/auth.md.new" "$C/specs/auth.md"
run preflight add-login
expect_code 1; expect_has 'ERROR .*REQ-001/AC-2 is in the main spec but neither in the MODIFIED block nor in Removed AC'

name="preflight: MODIFIED removes an AC explicitly"; fresh
awk '/increments the attempt counter/ { next } /^\*\*Was:\*\*/ { print "**Removed AC:** AC-2 — merged into REQ-002" } { print }' "$C/specs/auth.md" > "$C/specs/auth.md.new" && mv "$C/specs/auth.md.new" "$C/specs/auth.md"
run preflight add-login
expect_code 0; expect_not '^ERROR'

name="preflight: Removed AC as a list"; fresh
awk '/increments the attempt counter/ { next } /^\*\*Was:\*\*/ { print "**Removed AC:**"; print "- AC-2 — merged into REQ-002"; print "" } { print }' "$C/specs/auth.md" > "$C/specs/auth.md.new" && mv "$C/specs/auth.md.new" "$C/specs/auth.md"
run preflight add-login
expect_code 0; expect_not '^ERROR'

name="preflight/postmerge: blank line between Removed AC and the list"; fresh
awk '/increments the attempt counter/ { next } /^\*\*Was:\*\*/ { print "**Removed AC:**"; print ""; print "- AC-2 — merged into REQ-002"; print "" } { print }' "$C/specs/auth.md" > "$C/specs/auth.md.new" && mv "$C/specs/auth.md.new" "$C/specs/auth.md"
run preflight add-login
expect_code 0; expect_not '^ERROR'
cat > "$P/ai/specs/auth.md" <<'EOF'
# Spec: auth

## Requirements

### REQ-001: Password login

- [ ] AC-1: correct password logs in

### REQ-002: Lockout after 5 attempts

- [ ] AC-1: the fifth failed attempt locks the account
- [ ] AC-2: a locked account gets 423
EOF
run postmerge add-login
expect_code 0; expect_not '^ERROR'

name="preflight: ADDED collides with another main spec"; fresh
printf '# Spec: billing\n\n## Requirements\n\n### REQ-002: Invoice\n\n- [ ] AC-1: exists\n' > "$P/ai/specs/billing.md"
run preflight add-login
expect_code 1; expect_has 'ERROR .*REQ-002 \(ADDED\) already exists in ai/specs/billing.md — number collision'

name="preflight: ADDED collides with an active change"; fresh
mkdir -p "$P/ai/changes/other/specs"
printf '## ADDED\n\n### REQ-002: Other\n\n- [ ] AC-1: x\n' > "$P/ai/changes/other/specs/auth.md"
run preflight add-login
expect_code 1; expect_has 'ERROR .*is also added by active change'

name="preflight: MODIFIED of a nonexistent REQ"; fresh
sed -i.bak 's/^### REQ-001: Password login/### REQ-009: Password login/' "$C/specs/auth.md"; run preflight add-login
expect_code 1; expect_has 'ERROR .*REQ-009 \(MODIFIED\) does not exist'

name="preflight: parallel MODIFIED"; fresh
mkdir -p "$P/ai/changes/other/specs"
printf '## MODIFIED\n\n### REQ-001: Password login\n\n- [ ] AC-1: x\n- [ ] AC-2: y\n' > "$P/ai/changes/other/specs/auth.md"
run preflight add-login
expect_code 0; expect_has 'WARN .*REQ-001 is also changed by active change'

name="preflight: new domain"; fresh
mv "$C/specs/auth.md" "$C/specs/payments.md"
awk '/^## MODIFIED/ { exit } { print }' "$C/specs/payments.md" > "$C/specs/payments.md.new" && mv "$C/specs/payments.md.new" "$C/specs/payments.md"
run preflight add-login
expect_code 0; expect_has 'INFO .*new main spec ai/specs/payments.md'

name="preflight: delta spec file name with a space"; fresh
awk '/^## MODIFIED/ { exit } { print }' "$C/specs/auth.md" > "$C/specs/user auth.md" && rm "$C/specs/auth.md"
run preflight add-login
expect_code 0; expect_has 'INFO  ai/changes/add-login/specs/user auth\.md: new main spec ai/specs/user auth\.md'
expect_not 'No such file|delta without REQ'

# ---------------------------------------------------------------- postmerge
merged() {
  cat > "$P/ai/specs/auth.md" <<'EOF'
# Spec: auth

## Requirements

### REQ-001: Password login

- [ ] AC-1: correct password logs in
- [ ] AC-2: wrong password returns 401 and increments the attempt counter

### REQ-002: Lockout after 5 attempts

- [ ] AC-1: the fifth failed attempt locks the account
- [ ] AC-2: a locked account gets 423

## History
EOF
}
name="postmerge: valid merge"; fresh; merged; run postmerge add-login
expect_code 0; expect_has 'RESULT: OK'

name="postmerge: delta heading and Was: in main"; fresh; merged
printf '\n## ADDED\n\n**Was:** x\n' >> "$P/ai/specs/auth.md"; run postmerge add-login
expect_code 1; expect_has 'ERROR .*delta heading'; expect_has 'ERROR .*Was: line in the main spec'

name="postmerge: (unchanged) marker in main"; fresh; merged
sed -i.bak 's/^- \[ \] AC-1: correct password logs in$/- [ ] AC-1: correct password logs in (unchanged)/' "$P/ai/specs/auth.md"
run postmerge add-login
expect_code 1; expect_has 'ERROR .*\(unchanged\) marker in the main spec'

name="postmerge: REQ from the delta did not reach main"; fresh; run postmerge add-login
expect_code 1; expect_has 'ERROR .*REQ-002 \(ADDED\) did not reach the main spec'

name="postmerge: AC in main outside the block"; fresh; merged
sed -i.bak 's/^- \[ \] AC-2: a locked account gets 423/&\n/' "$P/ai/specs/auth.md"
awk '{ print } /a locked account gets 423/ { print "- [ ] AC-3: added off the top of the head" }' "$P/ai/specs/auth.md.bak" > "$P/ai/specs/auth.md"
run postmerge add-login
expect_code 1; expect_has 'ERROR .*REQ-002/AC-3 in the main spec but not in the delta block'

# ---------------------------------------------------------------- tasks
name="tasks: one record per task (state, ID, group, text); code blocks skipped"; fresh
printf '# Tasks\n\n## Implementation\n- [x] T-01: [BE] done one\n- [ ] T-02: [DB] migrate users\n\n```\n- [ ] T-99: example\n```\n## Fixes (round 1)\n- [ ] T-03: fix it\n' > "$C/tasks.md"
run tasks add-login
expect_code 0
expect_has "^DONE	T-01	Implementation	- \\[x\\] T-01: \\[BE\\] done one\$"
expect_has "^TODO	T-02	Implementation	- \\[ \\] T-02: \\[DB\\] migrate users\$"
expect_has "^TODO	T-03	Fixes \\(round 1\\)	"
expect_not "T-99"
name="tasks: no tasks.md → ERROR, exit 1"; fresh
rm -f "$C/tasks.md"
run tasks add-login
expect_code 1; expect_has "^ERROR .*tasks.md: missing"

# ---------------------------------------------------------------- next-req
name="next-req: max + 1, including the archive (a number does not come back)"; fresh
mkdir -p "$P/ai/changes/archive/2026-01-01-old/specs"
printf '### REQ-050: old\n' > "$P/ai/changes/archive/2026-01-01-old/specs/x.md"
run next-req
expect_code 0; expect_has '^REQ-051$'

name="next-req: number from a delta on another branch"; fresh
g checkout -q -b other; mkdir -p "$P/ai/changes/pay/specs"
printf '## ADDED\n\n### REQ-040: payment\n' > "$P/ai/changes/pay/specs/billing.md"
g add -A; g commit -m pay; g checkout -q main
run next-req
expect_code 0; expect_has '^REQ-041$'

# ---------------------------------------------------------------- cross-branch collisions
name="preflight: ADDED taken on the default branch"; fresh
g checkout -q -b feat; g checkout -q main
printf '# Spec: billing\n\n### REQ-002: Invoice\n\n- [ ] AC-1: the invoice is created\n' > "$P/ai/specs/billing.md"
g add -A; g commit -m billing; g checkout -q feat
run preflight add-login
expect_code 1; expect_has 'ERROR .*REQ-002 \(ADDED\) is already in main:ai/specs/billing.md — collision with the default branch'

name="preflight: the same ADDED in a delta on another branch"; fresh
g checkout -q -b other; mkdir -p "$P/ai/changes/pay/specs"
printf '## ADDED\n\n### REQ-002: payment\n\n- [ ] AC-1: x\n\n## MODIFIED\n\n### REQ-001: y\n' > "$P/ai/changes/pay/specs/billing.md"
g add -A; g commit -m pay; g checkout -q main
run preflight add-login
expect_code 0; expect_has 'WARN .*REQ-002 \(ADDED\) is also added by change pay on branch other — whoever archives second runs sdd-check renumber'; expect_not 'REQ-001 \(ADDED\)'

name="preflight: a change from another branch already archived"
mkdir -p "$P/ai/changes/archive/2026-01-01-pay"; printf '# x\n' > "$P/ai/changes/archive/2026-01-01-pay/proposal.md"
run preflight add-login
expect_not 'is also added by change pay'

name="preflight: duplicate number in main specs"; fresh
printf '# Spec: billing\n\n### REQ-001: Invoice\n\n- [ ] AC-1: x\n' > "$P/ai/specs/billing.md"
run preflight add-login
expect_code 1; expect_has 'ERROR .*REQ-001 also appears in ai/specs/.* — duplicate number'

# ---------------------------------------------------------------- renumber
name="renumber: ADDED to next-req in the change's files"; fresh
printf 'REQ-0021 is a different number\n' >> "$C/proposal.md"
run renumber add-login REQ-002
expect_code 0; expect_has 'specs/auth.md: REQ-002 -> REQ-003'; expect_has 'tasks.md: REQ-002 -> REQ-003'
grep -q '^### REQ-003: Lockout' "$C/specs/auth.md" && ok || bad "no REQ-003 in the delta"
grep -q 'REQ-002' "$C/specs/auth.md" "$C/tasks.md" && bad "REQ-002 left behind" || ok
grep -q 'REQ-0021' "$C/proposal.md" && ok || bad "longer number REQ-0021 touched"
grep -q '^### REQ-001: Password' "$C/specs/auth.md" && ok || bad "REQ-001 touched"

name="renumber: MODIFIED rejected"; fresh; run renumber add-login REQ-001
expect_code 1; expect_has 'is not in ADDED'

name="renumber: target number taken"; fresh; run renumber add-login REQ-002 REQ-001
expect_code 1; expect_has 'REQ-001 is taken'

name="renumber: explicit free number"; fresh; run renumber add-login REQ-002 REQ-010
expect_code 0; expect_has 'REQ-002 -> REQ-010'

# ---------------------------------------------------------------- status
name="status: one line per change"; fresh
printf 'Verdict: PASS\nCommit HEAD: abc1234\n' > "$C/verification.md"; run status
expect_code 0; expect_has 'add-login: Status=Approved tasks=2/3 verification=PASS@abc1234'

# The project records the plugin version that initialised it (/regent:init → .claude/regent.conf, key=value).
PLUGIN_VER=$(sed -n 's/.*"version"[ \t]*:[ \t]*"\([^"]*\)".*/\1/p' "$HERE/../../.claude-plugin/plugin.json" | head -1)
conf() { mkdir -p "$P/.claude"; printf '# Regent project settings\nother.key = x\nversion=%s\n' "$1" > "$P/.claude/regent.conf"; }

name="status: ai/docs/.draft present → one WARN about unaccepted init drafts"; fresh
mkdir -p "$P/ai/docs"; printf 'src/x.md\n' > "$P/ai/docs/.draft"; run status
expect_has '^WARN  ai/docs/ holds unaccepted init drafts — run /regent:init to review or discard$'
name="status: no ai/docs/.draft → no draft WARN"; fresh; run status
expect_not 'unaccepted init drafts'

name="status: Regent version recorded and current (comments and unknown keys ignored)"; fresh; conf "$PLUGIN_VER"; run status
expect_code 0; expect_has "^INFO  Regent version: $PLUGIN_VER \\(.claude/regent.conf\\)"; expect_not 'CHANGELOG'; expect_not '^WARN'

name="status: no .claude/regent.conf"; fresh; run status
expect_code 0
expect_has "^INFO  Regent version: not recorded .*CHANGELOG\\.md.*version=$PLUGIN_VER in .claude/regent.conf.*commit it"

name="status: .claude/regent.conf without a version key"; fresh; mkdir -p "$P/.claude"; printf 'other=1\n' > "$P/.claude/regent.conf"; run status
expect_code 0; expect_has '^INFO  Regent version: not recorded '

name="status: Regent version older than the plugin"; fresh; conf 0.9.0; run status
expect_code 0
expect_has "^INFO  Regent version: 0\\.9\\.0 .*plugin $PLUGIN_VER.*CHANGELOG\\.md.*version=$PLUGIN_VER in .claude/regent.conf"

name="status: Regent version newer than the plugin"; fresh
conf "$(echo "$PLUGIN_VER" | awk -F. '{ print $1 + 1 ".0.0" }')"; run status
expect_code 0; expect_has "^WARN  Regent version: .*plugin $PLUGIN_VER .*older than the project.*update"; expect_not 'CHANGELOG'

# minor + 10 sorts before the plugin as text ("1.14.0" < "1.4.3") but is newer as numbers
name="status: Regent version compared as numbers, not text"; fresh
conf "$(echo "$PLUGIN_VER" | awk -F. '{ print $1 "." $2 + 10 ".0" }')"; run status
expect_has '^WARN  Regent version: .*older than the project'

name="status: LOCAL mode reads .claude/regent.conf from the working tree, no commit advice"; fresh
printf 'ai/\n' > "$P/.gitignore"; conf 0.9.0; run status
expect_code 0; expect_has "^INFO  Regent version: 0\\.9\\.0 "; expect_not 'commit it'

name="status: artifact language — default en without the key"; fresh; conf "$PLUGIN_VER"; run status
expect_code 0; expect_has '^INFO  Artifact language: en \(default\)$'
name="status: artifact language from .claude/regent.conf"; fresh; conf "$PLUGIN_VER"; mkdir -p "$P/.claude"; printf 'language = pl\n' >> "$P/.claude/regent.conf"; run status
expect_code 0; expect_has '^INFO  Artifact language: pl \(\.claude/regent\.conf\)$'; expect_not '^WARN'
fresh; mkdir -p "$P/.claude"; printf 'language=pt-BR\n' > "$P/.claude/regent.conf"; run status; expect_has '^INFO  Artifact language: pt-BR '
name="status: invalid artifact language → one WARN without the value, en used"; fresh
mkdir -p "$P/.claude"; printf 'language=pl; rm -rf /\n' > "$P/.claude/regent.conf"; run status
expect_code 0; expect_has '^WARN  \.claude/regent\.conf: invalid language value — using en \(expected a code like pl or pt-BR\)$'
expect_has '^INFO  Artifact language: en '; expect_not 'rm -rf'
n=$(printf '%s\n' "$out" | grep -c 'invalid language'); [ "$n" -eq 1 ] && ok || bad "invalid language reported $n times, expected 1"

name="status: the conf reader library missing → one clear ERROR, no shell errors"; fresh
mkdir -p "$T/nolib"; cp "$CHECK" "$T/nolib/sdd-check.sh"
out=$(cd "$P" && "$BASH" "$T/nolib/sdd-check.sh" status 2>&1); code=$?
expect_code 1; expect_has '^ERROR .*lib/regent-conf\.sh: missing'; expect_not 'No such file|command not found'

# ---------------------------------------------------------------- drift
name="drift: unchanged since verification"; fresh
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse HEAD)" > "$C/verification.md"
run drift add-login
expect_code 0; expect_has 'unchanged since verification'

name="drift: a change outside the change's files raises no alarm"; printf 'x\n' >> "$P/src/other.ts"; run drift add-login
expect_code 0; expect_not 'WARN'

name="drift: a change file modified"; printf '// change\n' >> "$P/src/auth/login.ts"; run drift add-login
expect_has 'WARN .*src/auth/login.ts changed since verification'

name="drift: a change file committed after verification"; g add -A; g commit -m later; run drift add-login
expect_has 'WARN .*src/auth/login.ts changed since verification'

name="drift: a change file restored to its verified content raises no alarm"
g checkout "$(sed -n 's/^Commit HEAD: //p' "$C/verification.md")" -- src/auth/login.ts; run drift add-login
expect_not 'src/auth/login.ts'

name="drift: a path with a space gives exactly one warning"
mkdir -p "$P/tests/my dir"; printf 'x\n' > "$P/tests/my dir/a b.ts"; g add -A; g commit -m spaced
run drift add-login
expect_has 'WARN  tests/my dir/a b\.ts changed since verification'
[ "$(printf '%s\n' "$out" | grep -c 'changed since verification')" -eq 1 ] && ok || bad "expected one drift warning"
expect_has 'warnings=1\)'
g rm -q "tests/my dir/a b.ts"; g commit -m unspaced

name="drift: .git/index untouched although files are stat-dirty (hooks run it while agents commit)"
idx_before=$(stat -c '%y %s' "$P/.git/index" 2>/dev/null || stat -f '%m %z' "$P/.git/index")
sleep 1; touch "$P/src/auth/login.ts" "$P/src/other.ts"; run drift add-login
idx_after=$(stat -c '%y %s' "$P/.git/index" 2>/dev/null || stat -f '%m %z' "$P/.git/index")
[ "$idx_before" = "$idx_after" ] && ok || bad ".git/index rewritten: $idx_before -> $idx_after"
[ -e "$P/.git/index.lock" ] && bad "index.lock left behind" || ok

name="drift: commit not available"; fresh
printf 'Verdict: PASS\nCommit HEAD: deadbeefdeadbeef\n' > "$C/verification.md"; run drift add-login
expect_has 'WARN .*not available locally'

# The batch in changed_since must answer like one `rev-parse` + one `hash-object` per candidate (the reference
# below is that loop) for every kind of candidate, and must not start git per file.
ref_changed() {  # $1 = commit, then pathspecs
  ( cd "$P" || exit; rh=$1; shift
    { git diff -z --name-only "$rh" HEAD -- "$@"
      git --no-optional-locks status -z --porcelain --untracked-files=no --no-renames -- "$@" | tr '\0' '\n' | cut -c4- | tr '\n' '\0'
    } 2>/dev/null | tr '\0' '\n' | sort -u | while IFS= read -r f; do
      [ -n "$f" ] || continue
      old=$(git rev-parse -q --verify "$rh:$f" 2>/dev/null); new=""
      [ -f "$f" ] && new=$(git hash-object --path="$f" -- "$f" 2>/dev/null)
      [ "$old" = "$new" ] || printf '%s\n' "$f"
    done )
}
drift_files() { (cd "$P" && LC_ALL=C "$BASH" "$CHECK" drift add-login 2>&1 | sed -n 's/^WARN  \(.*\) changed since verification (.*$/\1/p'); }
mixed() {  # every kind of candidate under src/ and tests/
  fresh
  printf '*.txt text eol=crlf\n' > "$P/.gitattributes"
  mkdir -p "$P/src/dir" "$P/src/sub" "$P/src/was-dir" "$P/tests/my dir"
  printf 'a\nb\n' > "$P/src/crlf.txt"; printf 'keep\n' > "$P/src/keep.ts"; printf 'gone\n' > "$P/src/gone.ts"
  printf 'back\n' > "$P/src/back.ts"; printf 'x\n' > "$P/src/dir/a.ts"; printf 'x\n' > "$P/src/was-file"
  printf 'x\n' > "$P/src/was-dir/a.ts"; printf 'x\n' > "$P/src/mode.sh"; printf 'x\n' > "$P/tests/my dir/a b.ts"
  printf 'x\n' > "$P/src/zażółć.ts"; ln -s keep.ts "$P/src/link.ts"; ln -s dir "$P/src/dirlink"
  printf 'u\n' > "$P/src/unstaged.ts"; printf 's\n' > "$P/src/staged.ts"
  g add -A; g update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,src/sub
  g commit -m verified
  printf '# Design\n\n### Affected Files\n\n`src/`, `tests/`, `README.md`\n' > "$C/design.md"
  printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse --short HEAD)" > "$C/verification.md"
  # committed since: edited, added, deleted, restored later, mode only, file → directory, directory → file
  printf 'y\n' >> "$P/src/dir/a.ts"; printf 'new\n' > "$P/src/added.ts"; g rm -q src/gone.ts
  printf 'changed\n' > "$P/src/back.ts"; chmod +x "$P/src/mode.sh"
  g rm -q src/was-file; mkdir -p "$P/src/was-file"; printf 'x\n' > "$P/src/was-file/in.ts"
  g rm -q -r src/was-dir; printf 'x\n' > "$P/src/was-dir"
  printf 'y\n' >> "$P/tests/my dir/a b.ts"; printf 'y\n' >> "$P/src/zażółć.ts"; printf 'r\n' > "$P/README.md"
  g add -A; g commit -m later
  printf 'back\n' > "$P/src/back.ts"; g add src/back.ts; g commit -m restored
  # the working tree: unstaged, staged, deleted on disk, a symlink retargeted, line endings rewritten on disk only
  printf 'u2\n' > "$P/src/unstaged.ts"; printf 's2\n' > "$P/src/staged.ts"; g add src/staged.ts
  rm -f "$P/src/keep.ts"; rm -f "$P/src/link.ts"; ln -s added.ts "$P/src/link.ts"
  printf 'a\r\nb\r\n' > "$P/src/crlf.txt"; printf 'again\n' > "$P/src/gone.ts"
  g update-index --cacheinfo 160000,2222222222222222222222222222222222222222,src/sub
}
name="drift: the batch answers like the per-file comparison — Affected Files (edits, adds, deletes, modes, symlinks, a submodule, filters)"
mixed
want=$(ref_changed "$(sed -n 's/^Commit HEAD: //p' "$C/verification.md")" src/ tests/ README.md '*/README.md'); got=$(drift_files)
[ -n "$want" ] && [ "$got" = "$want" ] && ok || { out=$(printf 'want:\n%s\ngot:\n%s\n' "$want" "$got"); bad "the lines of drift differ from the reference"; }
for f in src/added.ts src/dir/a.ts src/gone.ts src/keep.ts src/staged.ts src/unstaged.ts src/sub src/was-dir 'tests/my dir/a b.ts' 'src/zażółć.ts' README.md; do
  printf '%s\n' "$got" | grep -qxF -- "$f" && ok || { out=$got; bad "not reported: $f"; }
done
for f in src/back.ts src/crlf.txt; do
  if printf '%s\n' "$got" | grep -qxF -- "$f"; then out=$got; bad "reported although its content is the verified one: $f"; else ok; fi
done

name="drift: the batch answers like the per-file comparison — the whole repo"
printf '# Design\n' > "$C/design.md"
want=$(ref_changed "$(sed -n 's/^Commit HEAD: //p' "$C/verification.md")" . ':(exclude)ai'); got=$(drift_files)
[ -n "$want" ] && [ "$got" = "$want" ] && ok || { out=$(printf 'want:\n%s\ngot:\n%s\n' "$want" "$got"); bad "the lines of drift differ from the reference"; }

name="drift: a file the batch cannot read — still the answer of the per-file comparison"
if [ "$(id -u)" -ne 0 ] && chmod 000 "$P/src/unstaged.ts" 2>/dev/null && ! cat "$P/src/unstaged.ts" >/dev/null 2>&1; then
  want=$(ref_changed "$(sed -n 's/^Commit HEAD: //p' "$C/verification.md")" . ':(exclude)ai'); got=$(drift_files)
  [ -n "$want" ] && [ "$got" = "$want" ] && ok || { out=$(printf 'want:\n%s\ngot:\n%s\n' "$want" "$got"); bad "the lines of drift differ from the reference"; }
  chmod 644 "$P/src/unstaged.ts"
else ok; fi

name="drift: the number of git processes does not grow with the number of changed files"
fresh
printf '# Design\n' > "$C/design.md"; g add -A; g commit -m design
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse HEAD)" > "$C/verification.md"
mkdir -p "$T/gitbin"; real_git=$(command -v git)
printf '#!/bin/sh\necho x >> "%s/git.calls"\nexec "%s" "$@"\n' "$T" "$real_git" > "$T/gitbin/git"; chmod +x "$T/gitbin/git"
calls() { rm -f "$T/git.calls"; out=$(cd "$P" && PATH="$T/gitbin:$PATH" "$BASH" "$CHECK" drift add-login 2>&1); ncalls=$(wc -l < "$T/git.calls" | tr -d ' '); }
printf 'x\n' > "$P/src/n0.ts"; g add -A; g commit -m one; calls; few=$ncalls
[ "$(printf '%s\n' "$out" | grep -c 'changed since verification')" -eq 1 ] && ok || bad "expected one changed file"
i=1; while [ $i -le 60 ]; do printf '%s\n' "$i" > "$P/src/n$i.ts"; i=$((i + 1)); done
g add -A; g commit -m many; i=1; while [ $i -le 20 ]; do printf 'edit\n' >> "$P/src/n$i.ts"; i=$((i + 1)); done
calls; many=$ncalls
[ "$(printf '%s\n' "$out" | grep -c 'changed since verification')" -eq 61 ] && ok || bad "expected 61 changed files"
[ "$many" -eq "$few" ] && [ "$many" -le 12 ] && ok || bad "git ran $few times for 1 changed file and $many times for 61"

# ---------------------------------------------------------------- drift-key
# The key answers "can the lines of drift have changed?": along a run of states, an equal key (the files of the
# change being equal) must mean equal "changed since verification" lines — checked at every step below.
dk_lines=""; dk_keys=""; dk_bad=""
warns() { (cd "$P" && "$BASH" "$CHECK" drift add-login 2>&1 | grep 'changed since verification'); }
key()   { (cd "$P" && "$BASH" "$CHECK" drift-key ${1:+"$1"} 2>&1); }
# every state seen so far: the same scoped key → the same lines; the repo-wide key at least as fine as the scoped
# one, except while a "gone" path exists on disk (a caller must not use the repo-wide key then)
dk_step() {
  kt=$(key add-login); k=$(printf '%s\n' "$kt" | cksum); kg=$(key | cksum); w=$(warns | cksum)
  for seen in $dk_keys; do
    case "$seen" in "$k"=*) [ "$seen" = "$k=$w" ] || dk_bad="$dk_bad [$1: the same scoped key, other drift lines]" ;; esac
  done
  dk_keys="$dk_keys $k=$w"
  for f in $(printf '%s\n' "$kt" | sed -n 's/^gone //p'); do [ -e "$P/$f" ] && return; done
  for seen in $dk_glob; do
    case "$seen" in "$kg"=*) [ "$seen" = "$kg=$k" ] || dk_bad="$dk_bad [$1: the same repo-wide key, another scoped key]" ;; esac
  done
  dk_glob="$dk_glob $kg=$k"
}
cksum() { command cksum | tr ' ' '-'; }
dk_glob=""
name="drift-key: unchanged repo → the same key twice, scoped and repo-wide"; fresh
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse HEAD)" > "$C/verification.md"
k1=$(key add-login); g1=$(key)
[ "$k1" = "$(key add-login)" ] && [ "$g1" = "$(key)" ] && ok || bad "key not stable"
printf '%s\n' "$k1" | head -n 1 | grep -qE '^commit [0-9a-f]{40}$' && ok || bad "scoped key does not start with the verified commit: $k1"
printf '%s\n' "$g1" | sed -n 2p | grep -qE '^head [0-9a-f]{40}$' && ok || bad "repo-wide key: no HEAD on its second line: $g1"
[ -d "$(printf '%s\n' "$g1" | sed -n 's/^top //p')/ai/changes" ] && ok || bad "repo-wide key does not start with the repo root: $g1"
dk_step start

name="drift-key: a file outside Affected Files — the repo-wide key changes, the scoped one does not"
printf 'x\n' >> "$P/src/other.ts"
[ "$k1" = "$(key add-login)" ] && ok || bad "scoped key changed"
[ "$g1" != "$(key)" ] && ok || bad "repo-wide key did not change"
dk_step outside

name="drift-key: an affected file modified, modified again, committed, restored, removed — a new key each time"
printf '// change\n' >> "$P/src/auth/login.ts"; k2=$(key add-login); dk_step modified
[ "$k1" != "$k2" ] && ok || bad "key the same after an edit"
printf '// more\n' >> "$P/src/auth/login.ts"; k3=$(key add-login); g3=$(key); dk_step modified-again
[ "$k2" != "$k3" ] && ok || bad "key the same after a second edit of a dirty file"
g add -A; dk_step staged
g commit -m later; k4=$(key add-login); dk_step committed
[ "$k3" != "$k4" ] && [ "$g3" != "$(key)" ] && ok || bad "key the same after the commit"
g checkout "$(sed -n 's/^Commit HEAD: //p' "$C/verification.md")" -- src/auth/login.ts; dk_step restored-staged
[ "$k4" != "$(key add-login)" ] && ok || bad "key the same after restoring the verified content"
rm -f "$P/src/auth/login.ts"; k5=$(key add-login); dk_step removed
g add -A; g commit -m removed; dk_step removal-committed
[ "$k5" != "$(key add-login)" ] && ok || bad "key the same after committing the removal"

name="drift-key: a file removed since verification is named: untracked on disk, drift reads it and the repo-wide key cannot see it"
printf '%s\n' "$(key add-login)" | grep -qx 'gone src/auth/login.ts' && ok || bad "no gone line after the removal"
git -C "$P" show "$(sed -n 's/^Commit HEAD: //p' "$C/verification.md"):src/auth/login.ts" > "$P/src/auth/login.ts"
k6=$(key add-login); g6=$(key); dk_step untracked-same
printf '%s\n' "$k6" | grep -qx 'gone src/auth/login.ts' && ok || bad "no gone line: $k6"
[ "$k6" != "$k5" ] && ok || bad "scoped key the same with the file back on disk"
printf '// edited while untracked\n' >> "$P/src/auth/login.ts"; dk_step untracked-edited
[ "$k6" != "$(key add-login)" ] && ok || bad "scoped key the same after editing the untracked file"
[ "$g6" = "$(key)" ] && ok || bad "repo-wide key changed for an untracked file (then the gone line is not needed)"

name="drift-key: a path with a space, and the commit of an unrelated file"
mkdir -p "$P/tests/my dir"; printf 'x\n' > "$P/tests/my dir/a b.ts"; g add "tests/my dir/a b.ts"; dk_step spaced-staged
g commit -m spaced; dk_step spaced
printf 'y\n' >> "$P/tests/my dir/a b.ts"; dk_step spaced-edited
k7=$(key add-login); printf 'z\n' > "$P/README.md"; g add README.md; g commit -m readme; dk_step unrelated-commit
[ "$k7" = "$(key add-login)" ] && ok || bad "scoped key changed by a commit outside Affected Files"

name="drift-key: equal keys always gave equal drift lines"
[ -z "$dk_bad" ] && ok || bad "$dk_bad"

name="drift-key: .git/index untouched although files are stat-dirty"
idx_before=$(stat -c '%y %s' "$P/.git/index" 2>/dev/null || stat -f '%m %z' "$P/.git/index")
sleep 1; touch "$P/src/other.ts" "$P/tests/my dir/a b.ts"; key add-login >/dev/null; key >/dev/null
idx_after=$(stat -c '%y %s' "$P/.git/index" 2>/dev/null || stat -f '%m %z' "$P/.git/index")
[ "$idx_before" = "$idx_after" ] && [ ! -e "$P/.git/index.lock" ] && ok || bad ".git/index rewritten: $idx_before -> $idx_after"

name="drift-key: no Affected Files — the whole repo except ai/"; fresh
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse HEAD)" > "$C/verification.md"
printf '# Design\n' > "$C/design.md"; g add -A; g commit -m design
k1=$(key add-login); printf 'x\n' >> "$P/src/other.ts"
[ "$k1" != "$(key add-login)" ] && ok || bad "key the same after an edit anywhere in the repo"
k1=$(key add-login); printf 'x\n' >> "$C/tasks.md"
[ "$k1" = "$(key add-login)" ] && ok || bad "key changed by a file under ai/"

name="drift-key: nothing to compare — unknown commit, no Commit HEAD, no verification.md, not a git repo"; fresh
printf 'Verdict: PASS\nCommit HEAD: deadbeefdeadbeef\n' > "$C/verification.md"; run drift-key add-login
expect_code 0; [ "$out" = nocompare ] && ok || bad "expected nocompare"
printf 'Verdict: PASS\n' > "$C/verification.md"; run drift-key add-login; [ "$out" = nocompare ] && ok || bad "expected nocompare"
rm -f "$C/verification.md"; run drift-key add-login; [ "$out" = nocompare ] && ok || bad "expected nocompare"
rm -rf "$P/.git"; run drift-key; expect_code 0; [ "$out" = nocompare ] && ok || bad "expected nocompare"
unset -f cksum

vtable() {  # $1 = verdict, $2 = Stage 3 status, $3 = AC status, $4 = optional re-verify section
  h=$(git -C "$P" rev-parse HEAD)
  printf '# Verification: add-login\n\nVerdict: %s\nDate: 2026-11-16\nCommit HEAD: %s\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 3 | Code Review | %s |\n\n## AC coverage (from Stage 2)\n| REQ/AC | Test | Status |\n|--------|------|--------|\n| REQ-001/AC-1 | tests/login.test.ts › logs in | %s |\n\n## Issues\n- [Stage 3] 🔴 history note outside a table\n%b' \
    "$1" "$h" "$2" "$3" "${4:-}" > "$C/verification.md"
}

name="drift: PASS without blocking markers → OK"; fresh; vtable PASS '⚠️ 2 warnings' '✅'; run drift add-login
expect_code 0; expect_not 'blocking marker'

name="drift: PASS with 🔴 in a stage row → ERROR"; fresh; vtable PASS '🔴 1 critical' '✅'; run drift add-login
expect_code 1; expect_has 'ERROR .*verification.md:.*Verdict PASS.*row "3"'

name="drift: PASS with ❌ in an AC row → ERROR"; fresh; vtable PASS '✅' '❌'; run drift add-login
expect_code 1; expect_has 'ERROR .*Verdict PASS.*row "REQ-001/AC-1"'

name="drift: FAIL with 🔴 → no marker ERROR"; fresh; vtable FAIL '🔴 1 critical' '✅'; run drift add-login
expect_not 'blocking marker'

name="drift: round format (f15ae14) — a Re-verify round overrides the earlier 🔴 → OK"; fresh
vtable PASS '🔴 1 critical' '✅' "\n## Re-verify 2 — 2026-11-16\n\nVerdict: PASS\nCommit HEAD: $(git -C "$P" rev-parse HEAD)\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 3 | Code Review | ✅ (fixed: file.ts:45) |\n"
run drift add-login
expect_code 0; expect_not 'blocking marker'

name="drift: round format — a fixed AC row not repeated in the Re-verify round → ERROR"; fresh
vtable PASS '✅' '❌' "\n## Re-verify 2 — 2026-11-16\n\nVerdict: PASS\nCommit HEAD: $(git -C "$P" rev-parse HEAD)\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 2 | Spec Compliance | ✅ |\n"
run drift add-login
expect_code 1; expect_has 'ERROR .*row "REQ-001/AC-1".*fixed: repeat the row with its new status in the latest Re-verify section'

vtable_run1() {  # new format: top header + "## Run 1" with its own Verdict/Commit HEAD (a stale one); $1 = top verdict, $2 = Stage 3 status of Run 1, $3 = optional re-verify section
  h=$(git -C "$P" rev-parse HEAD)
  printf '# Verification: add-login\n\nVerdict: %s\nDate: 2026-11-16\nCommit HEAD: %s\n\n## Run 1 — 2026-11-10\n\nVerdict: FAIL\nCommit HEAD: 0000000000000000000000000000000000000000\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 3 | Code Review | %s |\n\n### AC coverage (from Stage 2)\n| REQ/AC | Test | Status |\n|--------|------|--------|\n| REQ-001/AC-1 | tests/login.test.ts › logs in | ✅ |\n\n### Issues\n- [Stage 3] 🔴 history note outside a table\n%b' \
    "$1" "$h" "$2" "${3:-}" > "$C/verification.md"
}

name="drift: Run 1 section — the top header is the first Verdict / Commit HEAD, Run 1's stale ones are ignored"; fresh
vtable_run1 PASS '🔴 1 critical' "\n## Re-verify 2 — 2026-11-16\n\nVerdict: PASS\nCommit HEAD: $(git -C "$P" rev-parse HEAD)\n\n| # | Stage | Status |\n|---|-------|--------|\n| 1 | Tests | ✅ |\n| 3 | Code Review | ✅ (fixed: file.ts:45) |\n"
run drift add-login
expect_code 0; expect_not 'blocking marker'; expect_not 'not available locally'; expect_has 'unchanged since verification \('"$(git -C "$P" rev-parse HEAD)"'\)'

name="drift: Run 1 section — PASS on top with a 🔴 row of Run 1 not repeated → ERROR"; fresh
vtable_run1 PASS '🔴 1 critical'
run drift add-login
expect_code 1; expect_has 'ERROR .*Verdict PASS.*row "3"'

name="drift: Run 1 section — FAIL on top (Run 1's own FAIL does not matter) → no marker ERROR"; fresh
vtable_run1 FAIL '🔴 1 critical'
run drift add-login
expect_not 'blocking marker'

name="affected: comment, endpoint, bare paths and a file name"; fresh
cat > "$C/design.md" <<'EOF'
# Design: add-login

### Affected Files

<!-- This section is the reading contract for /apply-sdd and /verify-sdd -->

| Layer | Changes | Files |
|-------|---------|-------|
| Interface | POST /api/login, API/UI contract | src/auth/extra.ts, `src/auth/login.ts` |
| Domain | helper | `lockout.ts` |

## API
EOF
printf 'export const extra = 1;\n' > "$P/src/auth/extra.ts"
printf 'export const l = 1;\n' > "$P/src/lockout.ts"
printf 'export const x = 1;\n' > "$P/src/xlockout.ts"
g add -A; g commit -m design
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse HEAD)" > "$C/verification.md"
printf '// a\n' >> "$P/src/auth/extra.ts"; printf '// b\n' >> "$P/src/lockout.ts"; printf '// c\n' >> "$P/src/xlockout.ts"
run drift add-login
expect_has 'WARN .*src/auth/extra.ts changed since verification'
expect_has 'WARN .*src/lockout.ts changed since verification'
expect_not 'xlockout'
expect_not 'unchanged since verification'
g add -A; g commit -m work2
run diff add-login "$(git -C "$P" rev-parse HEAD~1)"
expect_not '/apply-sdd|/verify-sdd|/api/login|API/UI'
expect_has 'INFO .*src/xlockout.ts outside Affected Files \(possibly unrequested\)'

# ---------------------------------------------------------------- diff
name="diff: test integrity and scope"; fresh
base=$(git -C "$P" rev-parse HEAD)
printf 'it.only("REQ-002/AC-1", () => { expect(1).toBe(1); });\n' > "$P/tests/lockout.test.ts"
printf 'it("REQ-001/AC-1", () => { expect(1).toBe(1); });\n' > "$P/tests/login.test.ts"
rm "$P/tests/old.test.ts"
printf 'export const x = 2;\n' >> "$P/src/other.ts"
printf 'export const lock = 1;\n' > "$P/src/auth/lockout.ts"
g add -A; g commit -m work
run diff add-login "$base"
expect_code 0
expect_has 'WARN .*tests/old.test.ts test file removed'
expect_has 'WARN .*tests/login.test.ts fewer assertions than in the base \(2 -> 1\)'
expect_has 'WARN .*tests/lockout.test.ts test skip marker added'
expect_has 'INFO .*src/other.ts outside Affected Files'
expect_not 'src/auth/lockout.ts outside Affected Files'
expect_not 'base merges'

name="diff: a merge of the base — its files and its removed test left out, the branch's own kept, the INFO line"; fresh
base=$(git -C "$P" rev-parse HEAD)
g checkout -q -b feature
printf 'export const lock = 1;\n' > "$P/src/auth/lockout.ts"; printf 'export const own = 1;\n' > "$P/src/own.ts"
g add src/auth/lockout.ts src/own.ts; g commit -m "feat: lockout"
g checkout -q main
printf 'export const b = 1;\n' > "$P/src/base-only.ts"; printf 'export const b2 = 1;\n' > "$P/src/base2.ts"
g add src/base-only.ts src/base2.ts; g rm -q tests/old.test.ts; g commit -m "feat: on the base"
g checkout -q feature
g merge -q --no-edit main
run diff add-login "$base"
expect_code 0
expect_has '^INFO  base merges: 1 since the comparison base — files only the merged side changed are left out$'
expect_has 'INFO .*src/own.ts outside Affected Files'
expect_not 'src/base-only.ts'; expect_not 'src/base2.ts'; expect_not 'old.test.ts'
name="diff: … a merge resolution that changes a base file → reported"
g checkout -q main
printf 'export const b3 = 1;\n' > "$P/src/base3.ts"; g add src/base3.ts; g commit -m "feat: more on the base"
g checkout -q feature
g merge -q --no-commit main
printf 'export const b3 = 2;\n' > "$P/src/base3.ts"; g add src/base3.ts; g commit -q --no-edit
run diff add-login "$base"
expect_has '^INFO  base merges: 2 since'
expect_has 'INFO .*src/base3.ts outside Affected Files'
expect_not 'src/base-only.ts'
name="diff: … an uncommitted change to a file the base brought counts"
printf 'export const b = 9;\n' > "$P/src/base-only.ts"
run diff add-login "$base"
expect_has 'INFO .*src/base-only.ts outside Affected Files'

name="diff: base = parent of the change's first commit"; fresh
rm -rf "$P/.git"; git -C "$P" -c init.defaultBranch=main init -q
g add src tests; g commit -m base
g add -A; g commit -m tasks
first=$(git -C "$P" rev-parse HEAD)
run diff add-login
expect_has "parent of the first commit"; expect_has "comparison base: $first\\^"

name="diff: the first task's code commit precedes the trace commit (TRACKED)"; fresh
rm -rf "$P/.git"; git -C "$P" -c init.defaultBranch=main init -q
g add src tests ai/specs; g commit -m base
base_t=$(git -C "$P" rev-parse HEAD)
printf 'export const t01 = 1;\n' > "$P/src/t01.ts"; g add src; g commit -m "feat: limit config"
t1=$(git -C "$P" rev-parse --short HEAD)
sed -i.bak "s/commit: 1111111/commit: $t1/" "$C/tasks.md"; rm -f "$C/tasks.md.bak"
g add ai; g commit -m "docs: check off T-01"
run diff add-login
expect_has "comparison base: $t1[0-9a-f]*\\^"
expect_has 'INFO .*src/t01.ts outside Affected Files'
[ "$(git -C "$P" rev-parse "$t1^")" = "$base_t" ] && ok || bad "diff base is not the commit before T-01"

name="diff: change in the initial commit → merge-base"; fresh; run diff add-login
expect_has 'base: merge-base of HEAD with'

name="diff: no base"; fresh; git -C "$P" branch -q -m odd; run diff add-login
expect_code 1; expect_has 'ERROR .*no comparison base'

# ---------------------------------------------------------------- index
name="index: requirements index"; fresh; run index
expect_code 0; expect_has '^auth: REQ-001 Password login \(AC: 2\)$'

# ---------------------------------------------------------------- stale
name="stale: commit outside the SDD cycle"; fresh
mkdir -p "$P/ai/changes/archive/2000-01-01-old-login"
cp "$C/design.md" "$P/ai/changes/archive/2000-01-01-old-login/design.md"
g add -A; g commit -m archive
printf '// hotfix\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "hotfix login"
run stale
expect_has 'WARN .*old-login: .* hotfix login — change files touched outside the SDD cycle'
expect_has '^WARN  2000-01-01-old-login: [0-9a-f]{8} [0-9-]{10} hotfix login'
expect_not 'init|archive —'

name="stale: a commit from tasks.md belongs to the cycle"
printf '// bugfix\n' >> "$P/src/auth/login.ts"; printf -- '- [x] T-09: fix ✅\n' >> "$C/tasks.md"
g add -A; g commit -m "bugfix login"
run stale
expect_not 'bugfix login'

# ---------------------------------------------------------------- local mode (ai/changes/ outside the repo)
name="local ai/changes: stale and diff from hashes in tasks.md"; fresh
rm -rf "$P/.git"; git -C "$P" -c init.defaultBranch=main init -q
printf 'ai/changes/\n' > "$P/.gitignore"
g add -A; g commit -m base
mkdir -p "$P/ai/changes/archive/2000-01-01-old-login"
cp "$C/design.md" "$P/ai/changes/archive/2000-01-01-old-login/design.md"
printf '// t1\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "task one"
t1=$(git -C "$P" rev-parse --short HEAD)
printf '// hotfix\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "hotfix login"
printf -- '- [x] T-01: x ✅ (commit: %s)\n' "$t1" > "$P/ai/changes/archive/2000-01-01-old-login/tasks.md"
sed -i.bak "s/T-02: \[BE\] attempt counter/T-02: [BE] attempt counter ✅ (commit: $t1)/" "$C/tasks.md"
run stale
expect_has 'WARN .*hotfix login'; expect_not 'task one'
printf '# Proposal\n\n| Ticket | PROJ-7 |\n' > "$P/ai/changes/archive/2000-01-01-old-login/proposal.md"
printf '// squash\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "feat: (PROJ-7) squash from MR"
run stale
expect_not 'PROJ-7'; expect_has 'WARN .*hotfix login'
printf '// kap\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "fix: (PROJ-70) another ticket"
run stale
expect_has 'WARN .*PROJ-70'

run diff add-login
expect_has 'parent of the oldest commit from tasks.md'

# ---------------------------------------------------------------- TRACKED / LOCAL mode (context/sdd.md)
name="tracked: committed artifacts pass"; fresh; run change add-login
expect_not 'untracked'

name="tracked: an untracked artifact of an approved change is an ERROR"; fresh
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse --short HEAD)" > "$C/verification.md"
mkdir -p "$C/specs" && printf '# Spec: billing — Delta\n\n## INVARIANTS\n\n- INV-1: x\n' > "$C/specs/billing.md"
run change add-login
expect_code 1
expect_has 'ERROR .*add-login/verification.md: untracked in TRACKED mode'
expect_has 'ERROR .*add-login/specs/billing.md: untracked in TRACKED mode'
expect_not 'proposal.md: untracked'

name="tracked: a Draft is not committed yet — no ERROR"; fresh
rm -rf "$P/.git"; git -C "$P" -c init.defaultBranch=main init -q
g add src tests ai/specs; g commit -m base
sed -i.bak 's/| Status | Approved |/| Status | Draft |/' "$C/proposal.md"; rm -f "$C/proposal.md.bak"
run change add-login
expect_code 0; expect_not 'untracked'

name="local: ai/ in info/exclude — no untracked ERROR, nothing of ai/ in git"; fresh
rm -rf "$P/.git"; git -C "$P" -c init.defaultBranch=main init -q
(cd "$P" && printf '/ai/\n' >> "$(git rev-parse --git-path info/exclude)")
g add -A; g commit -m base
base_local=$(git -C "$P" rev-parse HEAD)
printf '// t2\n' >> "$P/src/auth/login.ts"; g add src; g commit -m "feat: attempt counter"
t2=$(git -C "$P" rev-parse --short HEAD)
printf 'export const lock = 1;\n' > "$P/src/auth/lockout.ts"; g add src; g commit -m "feat: lockout"
t3=$(git -C "$P" rev-parse --short HEAD)
sed -i.bak -e "s/commit: 1111111/commit: $t2/" -e "s/commit: 2222222/commit: $t2/" \
  -e "s/^- \[ \] T-03: \(.*\)$/- [x] T-03: \1 ✅ (commit: $t3 · tests: tests\/login.test.ts › locks)/" "$C/tasks.md"
rm -f "$C/tasks.md.bak"
printf 'Verdict: PASS\nCommit HEAD: %s\n' "$t3" > "$C/verification.md"
out=$(git -C "$P" ls-files ai); [ -z "$out" ] && ok || bad "ai/ is tracked in LOCAL mode"
run change add-login
expect_code 0; expect_not 'untracked'; expect_has '3/3 done'
run diff add-login
expect_has 'parent of the oldest commit from tasks.md'; expect_has "comparison base: $t2[0-9a-f]*\\^"
expect_not 'src/auth/lockout.ts outside Affected Files'
[ "$(git -C "$P" rev-parse "$t2^")" = "$base_local" ] && ok || bad "diff base is not the commit before the first task"
run next-req
expect_has '^REQ-003$'
run preflight add-login
expect_code 0
run drift add-login
expect_code 0; expect_has 'unchanged since verification'
run status
expect_has 'add-login: Status=Approved tasks=3/3 verification=PASS@'

name="stale: a squash without a key reproduces a cycle commit's state"; fresh
rm -rf "$P/.git"; git -C "$P" -c init.defaultBranch=main init -q
printf 'ai/changes/\n' > "$P/.gitignore"
g add -A; g commit -m base
mkdir -p "$P/ai/changes/archive/2000-01-01-old-login"
cp "$C/design.md" "$P/ai/changes/archive/2000-01-01-old-login/design.md"
git -C "$P" checkout -q -b feature
printf '// t1\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "task one"
printf '// t2\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "task two"
t2=$(git -C "$P" rev-parse --short HEAD)
printf -- '- [x] T-01: x ✅ (commit: %s)\n' "$t2" > "$P/ai/changes/archive/2000-01-01-old-login/tasks.md"
git -C "$P" checkout -q main
git -C "$P" -c user.name=t -c user.email=t@t merge -q --squash feature >/dev/null 2>&1
g commit -m "Login lockout (#12)"
run stale
expect_not 'Login lockout'
printf '// hotfix\n' >> "$P/src/auth/login.ts"; g add -A; g commit -m "hotfix after squash"
run stale
expect_has 'WARN .*hotfix after squash'; expect_not 'Login lockout'

# ---------------------------------------------------------------- overlap
mkchange() {  # $1 = name, $2 = the Affected Files line, $3 = the delta (optional)
  mkdir -p "$P/ai/changes/$1/specs"
  printf '# Design\n\n### Affected Files\n\n%s\n\n## API\n\n`src/not/affected.ts`\n' "$2" > "$P/ai/changes/$1/design.md"
  [ -z "${3:-}" ] || printf '%b' "$3" > "$P/ai/changes/$1/specs/auth.md"
}
name="overlap: one active change — nothing to report"; fresh; run overlap
expect_code 0; expect_has '^INFO  no two active changes share'; expect_has '^RESULT: OK'; expect_not 'WARN'

name="overlap: a shared REQ, a directory and a file under it, a bare file name — on both changes, each path once"
mkchange sso '`src/auth/`, `lockout.ts`, `tests/sso/a.test.ts`' '# Delta\n\n## MODIFIED\n\n### REQ-001: Password login\n\n- AC-1: x\n\n## INVARIANTS\n\n- **INV-1:** tests stay green\n'
mkchange pay '`src/pay/`, `README.md`' '# Delta\n\n## ADDED\n\n### REQ-003: Pay\n\n- AC-1: x\n'
run overlap
expect_code 0; expect_has '^RESULT: WARN \(errors=0 warnings=2\)'
expect_has '^WARN  ai/changes/add-login: overlaps sso — REQ-001, src/auth/login\.ts, src/auth/lockout\.ts, tests/sso/a\.test\.ts$'
expect_has '^WARN  ai/changes/sso: overlaps add-login — REQ-001, src/auth/login\.ts, src/auth/lockout\.ts, tests/sso/a\.test\.ts$'
expect_not 'pay'; expect_not 'affected\.ts'

name="overlap: a REQ or INV number counts in its domain — INV-1 of billing meets INV-1 of billing, not of auth; archived changes never"
mkchange refac '`docs/x.md`'; printf '# Delta\n\n## INVARIANTS\n\n- **INV-1:** api unchanged\n' > "$P/ai/changes/refac/specs/billing.md"
mkdir -p "$P/ai/changes/archive/2026-01-01-old/specs"
cp "$P/ai/changes/sso/design.md" "$P/ai/changes/archive/2026-01-01-old/design.md"; cp "$P/ai/changes/sso/specs/auth.md" "$P/ai/changes/archive/2026-01-01-old/specs/auth.md"
run overlap
expect_has 'warnings=2\)'; expect_not 'refac'; expect_not 'old'; expect_not 'INV'
mkchange refac2 '`docs/y.md`'; printf '# Delta\n\n## INVARIANTS\n\n- **INV-1:** schema unchanged\n\n## ADDED\n\n### REQ-001: Same number, other domain\n\n- AC-1: x\n' > "$P/ai/changes/refac2/specs/billing.md"
run overlap
expect_has '^WARN  ai/changes/refac: overlaps refac2 — INV-1 in billing$'
expect_has '^WARN  ai/changes/refac2: overlaps refac — INV-1 in billing$'
expect_not 'refac2: overlaps (sso|add-login)'; expect_has 'warnings=4\)'
name="overlap: the INV numbers of a domain in one item, runs shortened; a line reference after a path is dropped"
printf '# Delta\n\n## INVARIANTS\n\n- **INV-5:** e\n- **INV-1:** a\n- **INV-2:** b\n- **INV-3:** c\n- **INV-7:** g\n' > "$P/ai/changes/refac/specs/billing.md"
printf '# Delta\n\n## INVARIANTS\n\n- **INV-1:** a\n- **INV-2:** b\n- **INV-3:** c\n- **INV-4:** d\n- **INV-5:** e\n' > "$P/ai/changes/refac2/specs/billing.md"
mkchange refac '`src/pay/x.ts:57,69`'; mkchange refac2 '`src/pay/x.ts:12`'
run overlap
expect_has '^WARN  ai/changes/refac: overlaps refac2 — INV-1…3/5 in billing, src/pay/x\.ts$'
expect_has '^WARN  ai/changes/refac2: overlaps refac — INV-1…3/5 in billing, src/pay/x\.ts$'

name="overlap: the same bare file name, the same REQ added twice, a path in a code block or a comment"
rm -rf "$P/ai/changes/sso" "$P/ai/changes/pay" "$P/ai/changes/refac" "$P/ai/changes/refac2" "$P/ai/changes/archive"
mkchange a '`config.ts`, `./src/x.ts`' '# Delta\n\n## ADDED\n\n### REQ-009: A\n\n- AC-1: x\n\n## Notes\n\n```\n### REQ-001: in a code block\n```\n'
mkchange b '`config.ts`, `src/x.ts` <!-- `src/auth/login.ts` -->' '# Delta\n\n## ADDED\n\n### REQ-009: B\n\n- AC-1: x\n\n## REMOVED\n\n### REQ-002: Lockout\n\n**Reason:** gone\n'
run overlap
expect_has '^WARN  ai/changes/a: overlaps b — REQ-009, config\.ts, src/x\.ts$'
expect_has '^WARN  ai/changes/b: overlaps a — REQ-009, config\.ts, src/x\.ts$'
expect_has '^WARN  ai/changes/b: overlaps add-login — REQ-002$'
expect_has '^WARN  ai/changes/add-login: overlaps b — REQ-002$'
expect_not 'overlaps a — .*login'; expect_has 'warnings=4\)'

name="overlap: patterns — one matches a path of the other (* also over a /, as in a git pathspec) or lies under its directory; two different patterns are not compared; [id] is a name"
rm -rf "$P/ai/changes/a" "$P/ai/changes/b"
mkchange a '`src/*.test.ts`, `app/*/page.tsx`, `lib/a?c.ts`, `docs/*.md`, `*.sql`, `scripts/`'
mkchange b '`src/deep/x.test.ts`, `app/[id]/page.tsx`, `lib/abc.ts`, `lib/abbc.ts`, `docs/`, `src/a*.ts`, `db/x.sqlx`, `src.ts`, `*/build.sh`'
run overlap
expect_has '^WARN  ai/changes/a: overlaps b — src/deep/x\.test\.ts, app/\[id\]/page\.tsx, lib/abc\.ts, docs/\*\.md$'
expect_has '^WARN  ai/changes/b: overlaps a — src/deep/x\.test\.ts, app/\[id\]/page\.tsx, lib/abc\.ts, docs/\*\.md$'
expect_has '^WARN  ai/changes/b: overlaps add-login — src/auth/login\.ts, src/auth/lockout\.ts$'
expect_has 'warnings=4\)'
mkchange c '`app/[id]/page.tsx`, `src/auth`, `Makefile`'
run overlap
expect_has '^WARN  ai/changes/c: overlaps b — app/\[id\]/page\.tsx$'
expect_has '^WARN  ai/changes/c: overlaps add-login — src/auth/login\.ts, src/auth/lockout\.ts$'
expect_has '^WARN  ai/changes/c: overlaps a — app/\[id\]/page\.tsx$'

name="overlap: a change without design.md or a delta, no changes at all"
rm -rf "$P/ai/changes/a" "$P/ai/changes/b" "$P/ai/changes/c"; mkdir -p "$P/ai/changes/bare"
run overlap; expect_code 0; expect_not 'WARN'
rm -rf "$P/ai/changes"; mkdir -p "$P/ai/changes"; run overlap; expect_code 0; expect_has '^RESULT: OK'

# ---------------------------------------------------------------- SDD directory (dir in .claude/regent.conf)
# One scenario built under ai/ and under docs/sdd/: an archived change, a second active change, a branch adding the
# same REQ as add-login (the cross-ref path parsing). Every mode must answer the same, with the paths moved.
sdd_scenario() {  # $1 = the SDD directory
  fresh
  if [ "$1" != ai ]; then
    mkdir -p "$P/$(dirname "$1")"; g mv ai "$1"
    mkdir -p "$P/.claude"; printf '# Regent project settings\ndir = %s/\n' "$1" > "$P/.claude/regent.conf"; g add -A; g commit -m move
  fi
  D="$P/$1"
  mkdir -p "$D/changes/archive/2026-01-01-old/specs" "$D/changes/other/specs"
  printf '# Delta\n\n## ADDED\n\n### REQ-003: Other\n\n- AC-1: x\n' > "$D/changes/other/specs/auth.md"
  printf '# Design\n\n### Affected Files\n\n`src/auth/login.ts`\n' > "$D/changes/other/design.md"
  printf '# Proposal\n\n| Status | Draft |\n' > "$D/changes/other/proposal.md"
  printf '# Delta\n\n## ADDED\n\n### REQ-004: Old\n\n- AC-1: x\n' > "$D/changes/archive/2026-01-01-old/specs/auth.md"
  g add -A; g commit -m more
  g checkout -q -b feat/side; mkdir -p "$D/changes/side/specs"
  printf '# Delta\n\n## ADDED\n\n### REQ-002: Side\n\n- AC-1: x\n' > "$D/changes/side/specs/auth.md"
  g add -A; g commit -m side; g checkout -q main
}
sdd_outputs() {
  for m in "change add-login" "change other" "preflight add-login" "preflight other" "postmerge add-login" overlap next-req index "tasks add-login"; do
    echo "== $m"; run $m; printf '%s\n' "$out" "exit $code"
  done
}
name="dir: every mode answers the same under docs/sdd/ as under ai/, with the paths moved"
sdd_scenario ai; want=$(sdd_outputs | sed -E 's#(^|[^A-Za-z0-9_./-])ai/#\1docs/sdd/#g')
sdd_scenario docs/sdd; got=$(sdd_outputs)
if [ "$got" = "$want" ]; then ok; else out=$(diff <(printf '%s\n' "$want") <(printf '%s\n' "$got")); bad "outputs differ (< ai/ moved, > docs/sdd/)"; fi
printf '%s\n' "$got" | grep -q 'REQ-002 (ADDED) is also added by change side on branch feat/side' && ok || { out=$got; bad "no cross-branch REQ warning under docs/sdd/"; }
printf '%s\n' "$got" | grep -qx 'REQ-005' && ok || { out=$got; bad "next-req does not count docs/sdd/ (expected REQ-005)"; }
printf '%s\n' "$got" | grep -q '^WARN  docs/sdd/changes/add-login: overlaps other — src/auth/login\.ts$' && ok || { out=$got; bad "overlap does not name docs/sdd/"; }

name="dir: status names the SDD directory; ai/ next to it is not read"
run status; expect_code 0; expect_has '^INFO  SDD directory: docs/sdd/ \(\.claude/regent\.conf\)$'; expect_has '^INFO  add-login: Status=Approved'
mkdir -p "$P/ai/changes/stray"; printf '| Status | Draft |\n' > "$P/ai/changes/stray/proposal.md"; run status; expect_not 'stray'
rm -f "$P/.claude/regent.conf"; run status; expect_code 0; expect_has '^INFO  SDD directory: ai/ \(default\)$'; expect_has 'stray'

for d in .ai a/b/c/d/e/f/g; do
  name="dir: $d — a hidden or deep SDD directory works like any other"
  sdd_scenario "$d"; run status; expect_code 0
  expect_has "^INFO  SDD directory: ${d//./\\.}/ \(\\.claude/regent\\.conf\)\$"; expect_has '^INFO  add-login: Status=Approved'
  run next-req; expect_has '^REQ-005$'
  run overlap; expect_has "^WARN  ${d//./\\.}/changes/add-login: overlaps other — src/auth/login\\.ts\$"
done
name="dir: no .claude/regent.conf — the plugin option sdd_dir is the default; the project file wins over it"
rm -f "$P/.claude/regent.conf"
out=$(cd "$P" && CLAUDE_PLUGIN_OPTION_SDD_DIR=a/b/c/d/e/f/g CLAUDE_PLUGIN_OPTION_LANGUAGE=pl "$BASH" "$CHECK" status 2>&1); code=$?
expect_code 0; expect_has '^INFO  SDD directory: a/b/c/d/e/f/g/ \(plugin option sdd_dir\)$'; expect_has '^INFO  Artifact language: pl \(plugin option language\)$'
expect_has '^INFO  add-login: '
mkdir -p "$P/.claude"; printf 'dir=nope\n' > "$P/.claude/regent.conf"
out=$(cd "$P" && CLAUDE_PLUGIN_OPTION_SDD_DIR=a/b/c/d/e/f/g "$BASH" "$CHECK" status 2>&1); code=$?
expect_code 2; expect_has '^ERROR no nope/ directory'

name="dir: an invalid value → ai and a warning, never the raw value; a missing directory → exit 2"
for bad in '../up' '/abs/path' 'a/../b' '.git' 'x y' 'a;rm -rf /' 'a/./b'; do
  sdd_scenario ai >/dev/null; mkdir -p "$P/.claude"; printf 'dir=%s\n' "$bad" > "$P/.claude/regent.conf"; run status
  expect_code 0; expect_has '^WARN  \.claude/regent\.conf: invalid dir value — using ai \(expected a relative path like ai, .ai or docs/sdd\)$'
  expect_has '^INFO  SDD directory: ai/ \(default\)$'; expect_has '^INFO  add-login: '; expect_not 'rm -rf|/abs/'
done
mkdir -p "$P/.claude"; printf 'dir=nope\n' > "$P/.claude/regent.conf"; run status; expect_code 2; expect_has '^ERROR no nope/ directory'

# ---------------------------------------------------------------- recheck
# round <verdict> <security status>: verification.md of a round at HEAD, committed
round() { printf '# Verification\n\nVerdict: %s\nCommit HEAD: %s\n\n| # | Stage | Status |\n|---|---|---|\n| 3 | Code Review | 🔴 x |\n| 6 | Security Review | %s |\n' "$1" "$(git -C "$P" rev-parse --short HEAD)" "$2" > "$C/verification.md"
  g add ai; g commit -qm verify; }
edit() { mkdir -p "$(dirname "$P/$1")"; printf '%s\n' "${2:-// fix}" >> "$P/$1"; g add "$1"; g commit -qm "fix $1"; }

name="recheck: no verification.md → the first round, full"; fresh; run recheck add-login
expect_code 0; expect_has 'scope: full — no .*verification.md: the first round'; expect_has 'security: run'
name="recheck: only answers since (no file changed) → narrow, security kept"; fresh; round FAIL "✅"; run recheck add-login
expect_code 0; expect_has 'last round: [0-9a-f]+ \(FAIL\) — since then files: 0, lines: 0'
expect_has 'scope: narrow — no file changed since'; expect_has 'security: keep — its last status is "✅"'
name="recheck: a fix in Affected Files → narrow with the diff; code changed → security runs"; edit src/auth/login.ts; run recheck add-login
expect_has 'changed: src/auth/login.ts'; expect_has 'scope: narrow — review git diff [0-9a-f]+$'; expect_has 'security: run — code changed: src/auth/login.ts'
name="recheck: an uncommitted fix counts"; fresh; round FAIL "✅"; echo '// fix' >> "$P/src/auth/login.ts"; run recheck add-login
expect_has 'changed: src/auth/login.ts'
name="recheck: only tests and documents → narrow, security kept"; fresh; round FAIL "✅ PASS"; edit tests/new.test.ts; run recheck add-login
expect_has 'scope: narrow — review'; expect_has 'security: keep'
name="recheck: security not green (🔴, ⚠️, N/A, no row) → run"
for st in "🔴 XSS" "⚠️ WARN" "N/A"; do fresh; round FAIL "$st"; run recheck add-login; expect_has "security: run — its last status is not green: $st"; done
fresh; round FAIL "✅"; sed -i.b '/Security Review/d' "$C/verification.md"; rm -f "$C/verification.md.b"; run recheck add-login; expect_has 'not green: no Security Review row'
name="recheck: the last round's row decides"; fresh; round FAIL "🔴 XSS"; printf '\n## Re-verify 2\n\n| # | Stage | Status |\n|---|---|---|\n| 6 | Security Review | ✅ fixed |\n' >> "$C/verification.md"; run recheck add-login
expect_has 'security: keep — its last status is "✅ fixed"'
name="recheck: a changed delta spec, design or a new spec file → full"; fresh; round FAIL "✅"
spec=$(ls "$C"/specs/*.md | head -n 1); echo '- [ ] AC-9: new' >> "$spec"; run recheck add-login
expect_has "scope: full — the contract changed: ai/changes/add-login/specs/${spec##*/}"; expect_has 'security: run — the scope is full'
g checkout -- ai; echo x >> "$C/design.md"; g add ai; g commit -qm d; run recheck add-login; expect_has 'scope: full — the contract changed: ai/changes/add-login/design.md'
fresh; round FAIL "✅"; echo '## ADDED' > "$C/specs/other.md"; run recheck add-login; expect_has 'contract changed: ai/changes/add-login/specs/other.md'
name="recheck: a file outside Affected Files → full"; fresh; round FAIL "✅"; edit src/billing/pay.ts; run recheck add-login
expect_has 'scope: full — outside Affected Files: src/billing/pay.ts'
name="recheck: a large diff → full"; fresh; round FAIL "✅"; edit src/auth/login.ts "$(awk 'BEGIN { for (i = 0; i < 301; i++) print "// " i }')"; run recheck add-login
expect_has 'scope: full — a large diff'
name="recheck: a merge since the round, a commit that is gone or on another branch → full"; fresh; round FAIL "✅"
g checkout -qb side HEAD~1; edit README.md; g checkout -q -; g merge -q --no-edit side; run recheck add-login; expect_has 'scope: full — another branch was merged in'
fresh; round FAIL "✅"; sed -i.b 's/^Commit HEAD: .*/Commit HEAD: deadbeefdeadbeef/' "$C/verification.md"; rm -f "$C/verification.md.b"; run recheck add-login; expect_has 'scope: full — commit deadbeefdeadbeef of the last round is not available'
fresh; g checkout -qb side; edit src/auth/login.ts; round FAIL "✅"; cp "$C/verification.md" "$T/v"; g checkout -q -; cp "$T/v" "$C/verification.md"; run recheck add-login; expect_has 'of the last round is not in this branch'
name="recheck: LOCAL mode — the contract is compared by time"; fresh; g rm -rq --cached ai; echo /ai/ >> "$P/.git/info/exclude"; g commit -qm local
printf 'Verdict: FAIL\nCommit HEAD: %s\n' "$(git -C "$P" rev-parse HEAD)" > "$C/verification.md"; touch -t 202601010000 "$C"/specs/*.md "$C/design.md"; run recheck add-login
expect_has 'scope: narrow — no file changed'
touch -t 203001010000 "$C/design.md"; run recheck add-login; expect_has 'scope: full — the contract changed: ai/changes/add-login/design.md'

# ---------------------------------------------------------------- usage
name="usage: no arguments"; fresh; run
expect_code 2

name="usage: outside an SDD project"; out=$(cd "$T" && "$BASH" "$CHECK" status 2>&1); code=$?
expect_code 2; expect_has 'no ai/ directory'

name="usage: invalid name"; fresh; run change ../x
expect_code 2

echo "sdd-check tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
