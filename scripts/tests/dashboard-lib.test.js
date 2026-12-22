// Tests for templates/dashboard-lib.js — the pure logic of the board page. Fixtures inline, no DOM, no npm.
// Usage: node --test scripts/tests/dashboard-lib.test.js      (exit code 0 = all green; Node 18+)
// Node is a dev-only dependency of the gate (make check / make test); without it the gate prints SKIP.
"use strict";
// The page shows times in the browser's time zone: the tests run in UTC unless one sets another on purpose.
process.env.TZ = "UTC";
const test = require("node:test");
const assert = require("node:assert/strict");
const path = require("node:path");
const lib = require(path.join(__dirname, "..", "..", "templates", "dashboard-lib.js"));

const TAB = "\t";
const PROPOSAL = [
  "# Proposal: login",
  "",
  "| Field | Value |",
  "|-------|-------|",
  "| **Status** | `Approved` |",
  "| Type | feature |",
  "| Ticket | KEY-7 |",
  "| Created | 2026-10-01 |",
  "",
  "### Summary",
  "",
  "Let users log in",
  "",
  "## Decisions and assumptions",
  "",
  "| Date | Type | Issue | Resolution |",
  "|---|---|---|---|",
  "| 2026-10-02 | DECISION | tokens | JWT |",
  "| 2026-10-03 | AMEND | scope | no SSO |",
  "",
  "## Next",
  "",
  "| 2026-10-04 | DECISION | outside the section | ignored |",
].join("\n");
const TASKS = [
  "# Tasks: login",
  "",
  "## Setup",
  "- [x] T-01: [DB] Users table — no REQ: schema — verification: migration ✅ (commit: abc1234 · tests: m.sql)",
  "## Slice 1",
  "- [x] T-02: [BE] Login endpoint — REQ-001/AC-1, REQ-001/AC-2, INV-3 — verification: test ✅ (commit: def5678def · tests: t.js)",
  "- [X] T-03: Session — REQ-002 — verification: test",
  "- [ ] T-04: [FE] Form — no REQ: UI — verification: e2e",
  "```",
  "- [x] T-99: inside a code block",
  "```",
  "---",
  "Total: 4 tasks | Size: M",
].join("\r\n");
const VERIFICATION = [
  "# Verification: login",
  "",
  "Verdict: FAIL",
  "Date: 2026-10-20",
  "Commit HEAD: abc1234def",
  "",
  "| # | Stage | Status |",
  "|---|---|---|",
  "| 1 | Tests | ✅ 0 failing |",
  "| 2 | Spec Compliance | ❌ AC-2 |",
  "| 3 | Code Review | 🟡 2 |",
  "",
  "## Issues",
  "",
  "| 1 | not a stage | ❌ |",
  "",
  "## Re-verify after round 1",
  "",
  "Verdict: PASS (stages 1-2)",
  "",
  "| # | Etap | Status |",
  "|---|---|---|",
  "| 2 | Spec Compliance | ✅ PASS — 🟡 1 |",
].join("\n");

const change = (files, over) => Object.assign({ name: "login", dir: "login", place: "active", archived: "", updated: "2026-10-05", drift: 0, files: Object.entries(files) }, over);
const build = (files, over, live) => lib.model(change(files, over), lib.commitMap(""), live);
const tasks = (done, total) => Array.from({ length: total }, (_, i) => `- [${i < done ? "x" : " "}] T-0${i + 1}: [BE] Task ${i + 1} — REQ-001`).join("\n");
const approved = "| Status | Approved |\n";

test("meta: table row or 'Field: value', markers stripped, first word unless the value has a slash", () => {
  assert.equal(lib.meta(PROPOSAL, "Status"), "Approved");
  assert.equal(lib.meta(PROPOSAL, "Ticket"), "KEY-7");
  assert.equal(lib.meta("Verdict: PASS (stages 1-2)\nDate: 2026-10-20", "Verdict"), "PASS");
  assert.equal(lib.meta("**Verdict:** FAIL\r\n", "Verdict"), "FAIL");
  assert.equal(lib.meta("| Regent | 1.4.0/1.5.0 |", "Regent"), "1.4.0/1.5.0");
  assert.equal(lib.meta("Origin: hotfix hotfix/KEY-1-crash", "Origin"), "hotfix hotfix/KEY-1-crash");
  assert.equal(lib.meta("| Status | Draft |\n| Status | Approved |", "Status"), "Draft", "the first match wins");
  assert.equal(lib.meta("text Status: Draft", "Status"), "", "the field starts the line");
  assert.equal(lib.meta(PROPOSAL, "Missing"), "");
  assert.equal(lib.meta("", "Status"), "");
  assert.equal(lib.meta(undefined, "Status"), "");
});

test("parseTasks: done marks, ids, layer tags, commits, REQ tags, groups, size; code blocks skipped", () => {
  const t = lib.parseTasks(TASKS);
  assert.equal(t.size, "M");
  assert.deepEqual(t.list.map(x => x.id), ["T-01", "T-02", "T-03", "T-04"]);
  assert.deepEqual(t.list.map(x => x.done), [true, true, true, false]);
  assert.deepEqual(t.list.map(x => x.tag), ["DB", "BE", "", "FE"]);
  assert.deepEqual(t.list.map(x => x.grp), ["Setup", "Slice 1", "Slice 1", "Slice 1"]);
  assert.deepEqual(t.list.map(x => x.hash), ["abc1234", "def5678def", "", ""]);
  assert.deepEqual(t.list.map(x => x.title), ["Users table", "Login endpoint", "Session", "Form"]);
  assert.deepEqual(t.list[1].reqs, ["REQ-001", "INV-3"], "a REQ named twice counts once");
  assert.deepEqual(t.list[0].reqs, []);
  assert.deepEqual(lib.parseTasks(""), { list: [], size: "" });
  assert.deepEqual(lib.parseTasks(undefined), { list: [], size: "" });
});

test("model: tasks done and total, per layer, fields of the card", () => {
  const m = build({ "proposal.md": PROPOSAL, "tasks.md": TASKS, "verification.md": VERIFICATION, "specs/auth.md": "x" });
  assert.deepEqual([m.done, m.total, m.size], [3, 4, "M"]);
  assert.equal(lib.layerText(m), "DB 1/1, BE 2/2, FE 0/1", "an untagged task counts as BE");
  assert.deepEqual([m.key, m.type, m.status, m.ticket, m.created, m.origin, m.summary], ["active/login", "feature", "Approved", "KEY-7", "2026-10-01", "", "Let users log in"]);
  assert.deepEqual([m.verdict, m.vdate, m.vhead], ["FAIL", "2026-10-20", "abc1234def"]);
  assert.deepEqual(Object.keys(m.f), ["proposal.md", "tasks.md", "verification.md", "specs/auth.md"]);
  assert.equal(m.usage, null);
  const one = build({ "proposal.md": approved, "tasks.md": tasks(1, 2) });
  assert.equal(lib.layerText(one), "", "one layer: no split");
});

test("model: placeholder values of an unfilled template are dropped, legacy 'Typ' is read", () => {
  const m = build({ "proposal.md": "| Status | Draft |\n| Type | feature/bugfix/refactor |\n| Ticket | [KEY-123] |\n| Created | [YYYY-MM-DD] |\n\n### Summary\n\n[One sentence]\n" });
  assert.deepEqual([m.type, m.ticket, m.created, m.summary], ["", "", "", ""]);
  assert.equal(build({ "proposal.md": "| Typ | bugfix |\n| Ticket | none |\n" }).type, "bugfix");
  assert.equal(build({ "proposal.md": "| Ticket | NONE |\n" }).ticket, "");
  assert.equal(build({ "proposal.md": "| Data utworzenia | 2026-09-16 |\n" }).created, "2026-09-16", "legacy Created");
  assert.equal(build({ "proposal.md": "| Created | 2026-09-17 |\n| Data utworzenia | 2026-09-16 |\n" }).created, "2026-09-17");
  assert.equal(build({ "proposal.md": "| Date   | 2026-05-19 |\n" }).created, "2026-05-19", "legacy Date");
  assert.equal(build({ "proposal.md": "| Data | 2026-07-02 |\n" }).created, "2026-07-02", "legacy Polish Data");
  assert.equal(build({ "proposal.md": "| Created | 2026-09-17 |\n| Date | 2026-05-19 |\n" }).created, "2026-09-17", "Created wins");
  assert.equal(build({ "proposal.md": "| Date | Type | Issue | Resolution |\n|---|---|---|---|\n| Date | 2026-05-19 |\n" }).created, "", "the first Date row decides: the header of a decisions table is no date");
  assert.equal(build({ "proposal.md": "| Date | Type | Issue | Resolution |\n| Data | 2026-07-02 |\n" }).created, "2026-07-02");
  assert.deepEqual([lib.dated("2026-05-19"), lib.dated("Type"), lib.dated(""), lib.dated(undefined)], ["2026-05-19", "", "", ""]);
  const v = (src) => build({ "proposal.md": "| Status | Approved |\n", "verification.md": src }).vdate;
  assert.deepEqual([v("Verdict: PASS\nData: 2026-07-07\n"), v("| Data | 2026-10-30 |\n"), v("Date: 2026-11-09\nData: 2026-07-07\n")], ["2026-07-07", "2026-10-30", "2026-11-09"], "legacy Data: of the verification header");
  assert.equal(build({ "proposal.md": "| Type | spike |\n" }).type, "spike", "an unknown single-word type is kept");
  assert.equal(build({ "proposal.md": "### What is the problem?\n\nLogin loops\n" }).summary, "Login loops");
});

test("model: usage — usage.md for an archived change, else the live measurement", () => {
  const live = { total: { cost: 2 }, live: true };
  const md = "| Field | Value |\n|---|---|\n| Cost USD | 1.50 |\n| Active seconds | 900 |\n| Runs | 2 |\n| Prompts | 5 |\n| Calls | 40 |\n" +
    "| Input tokens | 100 |\n| Cache write tokens | 200 |\n| Cache read tokens | 300 |\n| Output tokens | 400 |\n| Regent | 1.4.0/1.5.0 |\n| Prices | 2026-11-03 |\n\n" +
    "| Started | Command | Regent | Active | Prompts | Calls | Input | Cache wr. | Cache rd. | Output | Cost |\n|---|---|---|---|---|---|---|---|---|---|---|\n" +
    "| 2026-10-01 10:00 | `/regent:propose` | 1.4.0 | 5m | 2 | 10 | 1k | 2k | 3k | 4k | $0.50 |\n\n" +
    "| Command | Model | Effort | Agent | Calls | Input | Cache wr. | Cache rd. | Output | Cost |\n|---|---|---|---|---|---|---|---|---|---|\n" +
    "| `/regent:propose` | claude-opus-4-8 | high | main | 10 | 1k | 2k | 3k | 4k | $0.50 |\n";
  assert.equal(build({ "proposal.md": approved }, {}, live).usage, live);
  assert.equal(build({ "proposal.md": approved, "usage.md": md }, {}, live).usage, live, "an active change ignores usage.md");
  const u = build({ "proposal.md": approved, "usage.md": md }, { place: "archive" }, live).usage;
  assert.deepEqual(u.total, { cost: 1.5, active: 900, runs: 2, prompts: 5, calls: 40, tin: 100, tcw: 200, tcr: 300, tout: 400, regent: "1.4.0/1.5.0" });
  assert.deepEqual([u.live, u.asof, u.runs.length, u.models.length], [false, "2026-11-03", 1, 1]);
  assert.deepEqual(u.runs[0], { start: "2026-10-01 10:00", cmd: "/regent:propose", ver: "1.4.0", active: "5m", prompts: "2", calls: "10", tin: "1k", tcw: "2k", tcr: "3k", tout: "4k", cost: "$0.50" });
  assert.deepEqual([u.models[0].cmd, u.models[0].model, u.models[0].agent, u.models[0].cost], ["/regent:propose", "claude-opus-4-8", "main", "$0.50"]);
  assert.equal(build({ "proposal.md": approved }, { place: "archive" }, live).usage, live, "archived by hand, no usage.md");
  assert.equal(lib.usageFromMd(""), null);
});

test("parseRuns: one run per stage table, title, verdict and date from its section", () => {
  const r = lib.parseRuns(VERIFICATION);
  assert.equal(r.length, 2);
  assert.deepEqual([r[0].title, r[0].verdict, r[0].date], ["", "FAIL", ""], "run 1 of several: verdict from its stages, no date (the header is the latest round)");
  assert.deepEqual(r[0].stages, [
    { n: 1, name: "Tests", status: "✅ 0 failing", k: "ok" },
    { n: 2, name: "Spec Compliance", status: "❌ AC-2", k: "bad" },
    { n: 3, name: "Code Review", status: "🟡 2", k: "warn" },
  ]);
  assert.deepEqual([r[1].title, r[1].verdict, r[1].date], ["Re-verify after round 1", "PASS (stages 1-2)", ""]);
  assert.deepEqual(r[1].stages.map(s => s.n + s.k), ["2ok"], "the legacy 'Etap' header opens a run too");
  assert.deepEqual(lib.parseRuns(""), []);
  assert.deepEqual(lib.parseRuns("Verdict: PASS\n\n| # | Stage | Status |\n|---|---|---|\n"), [], "a table without stage rows is no run");
  assert.deepEqual(lib.parseRuns("<!--\n| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | ✅ |\n-->\n"), [], "a commented-out example is no run");
  const bold = lib.parseRuns("**Verdict:** PASS\n**Date:** 2026-11-01\n| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | PASS |\n");
  assert.deepEqual([bold[0].verdict, bold[0].date], ["PASS", "2026-11-01"]);
});

test("currentStages: the latest run that checked a stage decides; stageSummary counts them", () => {
  const c = lib.currentStages(lib.parseRuns(VERIFICATION));
  assert.equal(c.map(s => s.n + s.k + s.run).join(" "), "1ok1 2ok2 3warn1");
  assert.equal(lib.stageSummary(c), "Verification stages: 2 passed, 1 with warnings, 0 failed, 0 not applicable");
  assert.deepEqual(lib.currentStages([]), []);
});

test("stageKind: the first marker decides, words only as whole words", () => {
  const kinds = { "✅ 0 failing, 🟡 2 notes": "ok", "❌ AC-2": "bad", "🔴 blocker": "bad", "FAIL": "bad", "BLOCK": "bad", "⚠️ slow": "warn",
    "WARN": "warn", "PASS": "ok", "ok": "ok", "N/A": "na", "🟡 2, ❌ 1": "warn", "failing tests": "", "okay": "", "": "" };
  for (const [status, k] of Object.entries(kinds)) assert.equal(lib.stageKind(status), k, status);
});

// name, files, change fields, then the expected row of STAGES, column, flag and next command
const PASS = "Verdict: PASS\nDate: 2026-10-20\n";
const HOTFIX_STUB = "# Proposal: fix-crash\n\n| Field | Value |\n|-------|-------|\n| Type | bugfix |\n| Status | Draft |\n\nOrigin: hotfix hotfix/KEY-1-crash\n";
const STAGE_CASES = [
    ["no proposal.md", { "tasks.md": tasks(1, 2) }, {}, "incomplete", "propose", ["warn", "incomplete"], "/regent:propose login"],
    ["Draft left by /regent:hotfix", { "proposal.md": HOTFIX_STUB }, {}, "hotfix", "propose", ["you", "hotfix follow-up"], "/regent:bugfix login"],
    ["Draft", { "proposal.md": "| Status | Draft |\n" }, {}, "draft", "propose", ["you", "awaits your approval"], "/regent:propose login"],
    ["Draft of another origin", { "proposal.md": "| Status | Draft |\n\nOrigin: hotfixes-review\n" }, {}, "draft", "propose", ["you", "awaits your approval"], "/regent:propose login"],
    ["Rejected", { "proposal.md": "| Status | Rejected |\n" }, {}, "rejected", "propose", ["bad", "rejected"], "/regent:archive login --abandon"],
    ["unknown status", { "proposal.md": "| Status | Parked |\n" }, {}, "status", "propose", ["warn", "Status: Parked"], "/regent:propose login"],
    ["no status", { "proposal.md": "# Proposal\n" }, {}, "status", "propose", ["warn", "Status: none"], "/regent:propose login"],
    ["Approved, no tasks.md", { "proposal.md": approved }, {}, "ready", "ready", null, "/regent:apply login"],
    ["Approved, 0 done", { "proposal.md": approved, "tasks.md": tasks(0, 3) }, {}, "ready", "ready", null, "/regent:apply login"],
    ["some done", { "proposal.md": approved, "tasks.md": tasks(2, 3) }, {}, "apply", "apply", null, "/regent:apply login --tasks 3"],
    ["all done, no verification.md", { "proposal.md": approved, "tasks.md": tasks(3, 3) }, {}, "unverified", "verify", ["you", "unverified"], "/regent:verify login"],
    ["verdict FAIL", { "proposal.md": approved, "tasks.md": tasks(3, 3), "verification.md": "Verdict: FAIL\n" }, {}, "failed", "verify", ["bad", "verification FAIL"], "/regent:verify login"],
    ["verification.md without a verdict", { "proposal.md": approved, "tasks.md": tasks(3, 3), "verification.md": "# Verification\n" }, {}, "failed", "verify", ["bad", "verification ?"], "/regent:verify login"],
    ["verdict PASS", { "proposal.md": approved, "tasks.md": tasks(3, 3), "verification.md": PASS }, {}, "close", "close", ["ok", "verified"], "/regent:archive login"],
    ["verdict PASS, code moved", { "proposal.md": approved, "tasks.md": tasks(3, 3), "verification.md": PASS }, { drift: 2 }, "drift", "close", ["warn", "code moved after verification"], "/regent:archive login"],
    ["PASS but a task reopened", { "proposal.md": approved, "tasks.md": tasks(2, 3), "verification.md": PASS }, {}, "apply", "apply", null, "/regent:apply login --tasks 3"],
    ["archived", { "proposal.md": approved }, { place: "archive" }, "archived", "done", null, ""],
    ["archived without a status", { "proposal.md": "# Proposal\n" }, { place: "archive" }, "archived", "done", null, ""],
    ["archived without proposal.md", {}, { place: "archive" }, "archived", "done", null, ""],
    ["archived as abandoned", { "proposal.md": "| Status | Abandoned |\n" }, { place: "archive" }, "abandoned", "done", ["muted", "abandoned"], ""],
    ["archived after a rejection", { "proposal.md": "| Status | Rejected |\n" }, { place: "archive" }, "abandoned", "done", ["muted", "abandoned"], ""],
];

test("stageOf: every stage and flag, from the files of a change", () => {
  for (const [name, files, over, stage, col, flag, next] of STAGE_CASES) {
    const m = build(files, over);
    assert.deepEqual({ stage: m.stage, col: m.col, flag: m.flag, next: m.next }, { stage, col, flag, next }, name);
  }
});

test("STAGES: the one stage table — every row is reachable and stageOf returns only what a row holds", () => {
  const ids = lib.STAGES.map(s => s.id);
  assert.equal(new Set(ids).size, ids.length, "ids are unique");
  assert.deepEqual([...new Set(STAGE_CASES.map(c => c[3]))].sort(), [...ids].sort(), "a case above for every row, a row for every case");
  const cols = lib.CYCLE.map(c => c.id);
  assert.deepEqual(cols, ["propose", "ready", "apply", "verify", "close", "done"]);
  assert.deepEqual(lib.COLUMNS, lib.CYCLE.slice(0, 5));
  for (const s of lib.STAGES) {
    assert.ok(cols.includes(s.col), s.id + ": column " + s.col);
    assert.equal(!!s.kind, !!s.flag, s.id + ": a flag has a kind and a kind has a flag");
    assert.ok(["", "you", "bad", "warn", "ok", "muted"].includes(s.kind), s.id + ": kind " + s.kind);
    assert.equal(s.cmd === "", s.col === "done", s.id + ": every active stage has a next command, an archived one none");
  }
  const named = lib.STAGES.filter(s => s.stage).map(s => s.stage);
  assert.equal(new Set(named).size, named.length, "stage names are unique");
  assert.equal(named.length, 9, "the nine stages of /regent:status Step 3.7");
  for (const [name, files, over, stage] of STAGE_CASES) {
    const m = build(files, over), row = lib.STAGES.find(s => s.id === stage);
    assert.equal(m.col, row.col, name);
    assert.equal(m.flag ? m.flag[0] : "", row.kind, name);
    if (m.flag && !["status", "failed"].includes(stage)) assert.equal(m.flag[1], row.flag, name);
    assert.equal(m.next.split(" ")[0], row.cmd ? "/regent:" + row.cmd : "", name);
  }
});

test("STAGES: every flag that waits on the user has its own words in reason()", () => {
  for (const s of lib.STAGES) {
    const m = { flag: s.kind ? [s.kind, s.flag] : null };
    assert.equal(lib.waits(m), ["you", "bad", "warn"].includes(s.kind), s.id);
    if (!lib.waits(m) || s.id === "status") continue;
    const [kind, what, how] = lib.reason(m);
    assert.equal(kind, s.kind, s.id);
    assert.ok(what && how && what !== s.flag, s.id + ": reason() falls back to the raw flag");
  }
});

// The summary of an active change as scripts/dashboard.sh writes it to data.js (CHANGE_AWK), here taken from
// the model of the same files; dashboard.test.sh checks the real one against the files.
const summaryOf = (m, over) => Object.assign({
  name: m.name, dir: m.c.dir, place: m.place, archived: "", updated: m.c.updated, drift: m.drift, health: m.health ? [m.health.errors, m.health.warnings] : [0, 0],
  type: lib.meta(m.f["proposal.md"], "Type") || lib.meta(m.f["proposal.md"], "Typ"), status: m.status, ticket: lib.meta(m.f["proposal.md"], "Ticket"),
  created: lib.meta(m.f["proposal.md"], "Created"), size: m.size, done: m.done, total: m.total, verdict: m.verdict, vdate: m.vdate, summary: m.summary,
  origin: m.origin, proposal: m.hasProposal ? 1 : 0, verification: m.hasVerification ? 1 : 0, todo: m.todo, layers: m.layers,
  vruns: m.vruns, stages: m.stages.map(s => [s.n, s.name, s.status, s.run]),
}, over);

test("cardModel: the card of an active change from its summary in data.js — no file is read", () => {
  const full = build({ "proposal.md": PROPOSAL, "tasks.md": TASKS, "verification.md": VERIFICATION });
  const live = { total: { cost: 2, active: 60 }, live: true };
  const s = summaryOf(full, { sig: "123" });
  const m = lib.cardModel(s, live);
  assert.deepEqual([m.key, m.name, m.place, m.c], ["active/login", "login", "active", s]);
  assert.deepEqual([m.type, m.status, m.ticket, m.created, m.origin, m.summary], ["feature", "Approved", "KEY-7", "2026-10-01", "", "Let users log in"]);
  assert.deepEqual([m.done, m.total, m.size, m.todo], [3, 4, "M", "T-04"]);
  assert.deepEqual(m.layers, [["DB", 1, 1], ["BE", 2, 2], ["FE", 0, 1]]);
  assert.equal(lib.layerText(m), "DB 1/1, BE 2/2, FE 0/1");
  assert.deepEqual([m.verdict, m.vdate, m.vruns], ["FAIL", "2026-10-20", 2]);
  assert.deepEqual(m.stages, full.stages, "stages of the card: number, name, status, kind and the run that checked them");
  assert.deepEqual(m.stages.map(x => x.k + x.run), ["ok1", "ok2", "warn1"]);
  assert.equal(m.usage, live);
  assert.equal(lib.cardModel(s, undefined).usage, null);
  assert.equal(m.f, undefined, "a card holds no files");
  assert.deepEqual([m.stage, m.col, m.flag, m.next], ["apply", "apply", null, "/regent:apply login --tasks 4"]);
});

// ---------- health (sdd-check.sh change) ----------
const HEALTH = [
  "ERROR ai/changes/login/proposal.md: Status 'approved' — allowed: Draft / Approved / Rejected",
  "WARN  ai/changes/login/tasks.md:9 T-04 without verification:",
  "ERROR ai/changes/login/specs/auth.md:14 REQ-001 without AC",
  "WARN  tasks.md: REQ-002/AC-1 has no task",
  "ERROR ai/changes/login/specs/: no delta spec",
  "WARN  ai/changes/login/my notes.md:3 <img src=x onerror=alert(1)> & more",
  "INFO  tasks.md: 2/5 done",
  "RESULT: ERROR (errors=3 warnings=3)",
  "",
].join("\n");

test("healthInfo: the chip of a card from the counts — nothing when the change is clean", () => {
  assert.equal(lib.healthInfo([0, 0]), null);
  for (const v of [undefined, null, "", [], ["x", -2], [NaN]]) assert.equal(lib.healthInfo(v), null, JSON.stringify(v));
  assert.deepEqual(lib.healthInfo([2, 13]), { errors: 2, warnings: 13, kind: "bad", text: "2 errors, 13 warnings" });
  assert.deepEqual(lib.healthInfo([1, 0]), { errors: 1, warnings: 0, kind: "bad", text: "1 error" });
  assert.deepEqual(lib.healthInfo([0, 1]), { errors: 0, warnings: 1, kind: "warn", text: "1 warning" });
  assert.deepEqual(lib.healthInfo(["3", "0"]), { errors: 3, warnings: 0, kind: "bad", text: "3 errors" });
});

test("preflightInfo: the counts of sdd-check.sh preflight, shown only in Propose and Approved", () => {
  for (const st of lib.PREFLIGHT_STAGES) assert.deepEqual(lib.preflightInfo([1, 0], st), { errors: 1, warnings: 0, kind: "bad", text: "1 error" }, st);
  assert.deepEqual(lib.PREFLIGHT_STAGES, ["draft", "hotfix", "status", "ready"]);
  // a cached answer of a change that moved on, was rejected or has no proposal is not shown
  for (const st of ["incomplete", "rejected", "apply", "unverified", "failed", "close", "drift", "archived", ""]) assert.equal(lib.preflightInfo([1, 2], st), null, st);
  assert.equal(lib.preflightInfo([0, 0], "draft"), null);
  assert.equal(lib.preflightInfo(undefined, "draft"), null);
});

test("healthChip: one chip for change and preflight — the counts summed, each check named in the tooltip", () => {
  const card = (s) => lib.cardModel(Object.assign({ name: "x", dir: "x", place: "active", proposal: 1 }, s), null);
  assert.equal(lib.healthChip(card({ status: "Draft", health: [0, 0], preflight: [0, 0] })), null);
  assert.deepEqual(lib.healthChip(card({ status: "Approved", health: [0, 2] })),
    { errors: 0, warnings: 2, kind: "warn", text: "2 warnings", title: "sdd-check.sh change x: 2 warnings — the lines are in the panel", draft: false });
  assert.deepEqual(lib.healthChip(card({ status: "Draft", health: [0, 2], preflight: [1, 1] })),
    { errors: 1, warnings: 3, kind: "bad", text: "1 error, 3 warnings", title: "sdd-check.sh change x: 2 warnings; sdd-check.sh preflight x: 1 error, 1 warning — the lines are in the panel", draft: false },
    "a draft with a preflight error: the full chip — a collision is no unfinished part");
  assert.deepEqual(lib.healthChip(card({ status: "Approved", preflight: [0, 1] })).title, "sdd-check.sh preflight x: 1 warning — the lines are in the panel");
  // past Approved: the preflight answer the hooks still carry is not counted
  const applying = card({ status: "Approved", done: 1, total: 2, health: [0, 1], preflight: [3, 0] });
  assert.equal(applying.stage, "apply");
  assert.equal(applying.preflight, null);
  assert.equal(lib.healthChip(applying).text, "1 warning");
  assert.equal(lib.healthChip(card({ status: "Approved", done: 1, total: 2, preflight: [3, 0] })), null);
  // the side panel's model reads the lines of active/<dir>.js; pf is no field of either model
  const full = lib.model({ name: "x", dir: "x", place: "active", files: [["proposal.md", "| Status | Draft |"]], preflight: [1, 0], pchecks: "ERROR ai/changes/x/specs/a.md:5 REQ-001 (ADDED) already exists\nINFO  ok" }, lib.commitMap(""), null);
  assert.deepEqual(full.preflight, { errors: 1, warnings: 0, kind: "bad", text: "1 error" });
  assert.deepEqual(full.pchecks, [{ level: "ERROR", file: "specs/a.md", line: 5, text: "REQ-001 (ADDED) already exists" }]);
  assert.equal("pf" in full, false);
  assert.equal("pf" in card({ status: "Draft" }), false);
});

test("healthChip: a draft (no proposal, Status Draft, a hotfix stub) gets a muted chip — the full one once it leaves", () => {
  const card = (s) => lib.cardModel(Object.assign({ name: "x", dir: "x", place: "active", proposal: 1 }, s), null);
  assert.deepEqual(lib.DRAFT_STAGES, ["incomplete", "draft", "hotfix"]);
  const draft = lib.healthChip(card({ status: "Draft", health: [3, 1] }));
  assert.deepEqual([draft.kind, draft.text, draft.draft, draft.errors, draft.warnings], ["muted", "draft: 4 to fill", true, 3, 1]);
  assert.ok(draft.title.startsWith("sdd-check.sh change x: 3 errors, 1 warning — the lines are in the panel; expected while the change is a draft"), draft.title);
  assert.equal(lib.healthChip(card({ proposal: 0, health: [2, 0] })).text, "draft: 2 to fill", "no proposal yet");
  assert.equal(lib.healthChip(card({ status: "Draft", origin: "hotfix hotfix/KEY-1", health: [2, 0] })).kind, "muted", "a /regent:hotfix stub");
  assert.equal(lib.healthChip(card({ status: "Draft", health: [0, 1], preflight: [0, 2] })).text, "draft: 3 to fill", "preflight warnings count too");
  // out of the draft: the same counts shout again
  for (const s of [{ status: "Approved" }, { status: "Rejected" }, { status: "Review" }]) {
    const c = lib.healthChip(card(Object.assign({ health: [3, 1] }, s)));
    assert.deepEqual([c.kind, c.text, c.draft], ["bad", "3 errors, 1 warning", false], s.status);
  }
  // the card and the panel model agree; the panel keeps the full Health section (m.health)
  const full = lib.model({ name: "x", dir: "x", place: "active", files: [["proposal.md", "| Status | Draft |"]], health: [3, 1], checks: "" }, lib.commitMap(""), null);
  assert.deepEqual(lib.healthChip(full), draft);
  assert.deepEqual(full.health, { errors: 3, warnings: 1, kind: "bad", text: "3 errors, 1 warning" });
});

test("staleInfo: the commits that changed an archived change's files outside the cycle — by dir, an older cache by name", () => {
  const st = {
    "old-fix": ["c441c02d 2026-02-01 hotfix: quick <b>patch</b>", "84230746 2026-03-01 chore: x", "… and 3 more commits outside the cycle"],
    "2026-01-05-broken": ["git log failed — skipped"],
  };
  const a = { name: "old-fix", dir: "2026-01-02-old-fix" };
  const i = lib.staleInfo(st, a);
  assert.equal(i.n, 5);
  assert.equal(i.text, "5 commits outside the cycle");
  assert.deepEqual(i.commits[0], { hash: "c441c02d", date: "2026-02-01", subj: "hotfix: quick <b>patch</b>" });
  assert.equal(i.more, 3);
  assert.deepEqual(i.other, []);
  assert.match(i.title, /^5 commits changed its Affected Files after the archive/);
  assert.equal(lib.staleInfo({ x: ["abcdef12 2026-01-01 one"] }, { name: "x", dir: "2026-01-01-x" }).text, "1 commit outside the cycle");
  // a line keyed by the directory (a failed git log names it so): no count, the line kept
  const b = lib.staleInfo(st, { name: "broken", dir: "2026-01-05-broken" });
  assert.deepEqual([b.n, b.text, b.other], [0, "not checked", ["git log failed — skipped"]]);
  for (const [v, x] of [[st, { name: "clean", dir: "2026-01-01-clean" }], [{}, a], [undefined, a], [null, a], [st, null],
    [{ constructor: ["abcdef12 2026-01-01 x"] }, { name: "toString", dir: "y" }], [{ "old-fix": "not a list" }, a], [{ "old-fix": [] }, a]])
    assert.equal(lib.staleInfo(v, x), null, JSON.stringify([v, x]));
  // sdd-check.sh stale names the archive directory: two archived changes of one name keep their own lines
  const two = { "2026-01-01-x": ["abcdef12 2026-02-01 one"], "2026-03-01-x": ["bcdef123 2026-04-01 two", "cdef1234 2026-04-02 three"] };
  assert.equal(lib.staleInfo(two, { name: "x", dir: "2026-01-01-x" }).n, 1);
  assert.equal(lib.staleInfo(two, { name: "x", dir: "2026-03-01-x" }).n, 2);
  assert.equal(lib.staleInfo(two, { name: "x", dir: "2026-05-01-x" }), null, "no line names its directory, none its name");
  assert.equal(lib.staleInfo({ "2026-01-01-x": ["abcdef12 2026-02-01 one"], x: ["bcdef123 2026-04-01 old cache"] }, { name: "x", dir: "2026-01-01-x" }).n, 1, "the directory wins over the name");
});

test("parseHealth: the ERROR / WARN lines with the file and line they name; INFO and RESULT are not health", () => {
  assert.deepEqual(lib.parseHealth(HEALTH), [
    { level: "ERROR", file: "proposal.md", line: 0, text: "Status 'approved' — allowed: Draft / Approved / Rejected" },
    { level: "WARN", file: "tasks.md", line: 9, text: "T-04 without verification:" },
    { level: "ERROR", file: "specs/auth.md", line: 14, text: "REQ-001 without AC" },
    { level: "WARN", file: "", line: 0, text: "tasks.md: REQ-002/AC-1 has no task" },
    { level: "ERROR", file: "", line: 0, text: "ai/changes/login/specs/: no delta spec" },
    // a file name with a space is not split into a location: the whole line stays the text
    { level: "WARN", file: "", line: 0, text: "ai/changes/login/my notes.md:3 <img src=x onerror=alert(1)> & more" },
  ]);
  for (const v of ["", undefined, null, "INFO  nothing\n"]) assert.deepEqual(lib.parseHealth(v), [], JSON.stringify(v));
  assert.deepEqual(lib.parseHealth("ERROR one\r\nWARN  two\r\n").map(x => x.text), ["one", "two"], "CRLF");
});

test("sddDir / parseHealth: the SDD directory of data.js — the lines under it name a file, ai/ lines then do not", () => {
  assert.equal(lib.sddDir("docs/sdd"), "docs/sdd");
  assert.equal(lib.sddDir(".sdd"), ".sdd");
  for (const v of [undefined, null, "", "../x", "/abs", "a/../b", ".git", "a b", "a/", 7]) assert.equal(lib.sddDir(v), "ai", JSON.stringify(v));
  const moved = HEALTH.replace(/ai\/changes\//g, "docs/sdd/changes/");
  assert.deepEqual(lib.parseHealth(moved, "docs/sdd"), lib.parseHealth(HEALTH).map(x => ({ ...x, text: x.text.replace(/ai\/changes\//g, "docs/sdd/changes/") })));
  assert.equal(lib.parseHealth(HEALTH, "docs/sdd")[0].file, "", "an ai/ line under docs/sdd names no file");
  assert.equal(lib.parseHealth("ERROR docsXsdd/changes/x/tasks.md:1 y", "docs.sdd")[0].file, "", "the . of the directory is literal");
  const m = lib.model({ name: "x", dir: "x", place: "active", sdd: "docs/sdd", files: [["proposal.md", "| Status | Draft |"]], checks: "WARN  docs/sdd/changes/x/tasks.md:3 T-01 open" }, lib.commitMap(""), null);
  assert.deepEqual(m.checks[0], { level: "WARN", file: "tasks.md", line: 3, text: "T-01 open" });
});

test("health text is raw in the model: the page escapes it (esc) — markup in an artifact stays text", () => {
  const x = lib.parseHealth(HEALTH)[5];
  assert.match(x.text, /<img src=x onerror=alert\(1\)> & more$/);
  assert.equal(lib.esc(x.text).includes("<"), false);
  assert.match(lib.esc(x.text), /&lt;img src=x onerror=alert\(1\)&gt; &amp; more$/);
});

test("health: the card and the panel model carry the same chip; the panel also the lines", () => {
  const files = { "proposal.md": PROPOSAL, "tasks.md": TASKS };
  const full = build(files, { health: [3, 3], checks: HEALTH });
  const card = lib.cardModel(summaryOf(full), null);
  assert.deepEqual(card.health, { errors: 3, warnings: 3, kind: "bad", text: "3 errors, 3 warnings" });
  assert.deepEqual(full.health, card.health);
  assert.equal(full.checks.length, 6);
  assert.equal(card.checks, undefined, "a card holds no lines");
  // health is no stage: the same column, flag and next command with and without it
  const clean = build(files);
  assert.equal(clean.health, null);
  assert.deepEqual(clean.checks, []);
  assert.deepEqual([full.stage, full.col, full.flag, full.next, lib.waits(full)], [clean.stage, clean.col, clean.flag, clean.next, lib.waits(clean)]);
  // an active file of an older build has no health lines
  assert.deepEqual(build(files, { health: [1, 0] }).checks, []);
});

test("cardModel: template placeholders dropped like in model(); a summary with fields missing still gives a card", () => {
  const m = lib.cardModel({ name: "x", dir: "x", place: "active", type: "feature/bugfix/refactor", ticket: "[KEY-123]", created: "[YYYY-MM-DD]", status: "Draft", proposal: 1 }, null);
  assert.deepEqual([m.type, m.ticket, m.created], ["", "", ""]);
  assert.equal(lib.cardModel({ name: "x", dir: "x", place: "active", ticket: "none", proposal: 1 }, null).ticket, "");
  assert.deepEqual([m.done, m.total, m.layers, m.stages, m.vruns, m.todo, m.summary, m.drift, m.health], [0, 0, [], [], 0, "", "", 0, null]);
  assert.deepEqual([m.stage, m.flag, m.next], ["draft", ["you", "awaits your approval"], "/regent:propose x"]);
  assert.equal(lib.layerText(m), "");
});

test("cardModel: every stage and flag from the summary alone — the same card as from the files", () => {
  for (const [name, files, over, stage, col, flag, next] of STAGE_CASES) {
    if (over.place === "archive") continue;  // archived changes are rows of the archive table, not cards
    const full = build(files, over), m = lib.cardModel(summaryOf(full), null);
    assert.deepEqual({ stage: m.stage, col: m.col, flag: m.flag, next: m.next }, { stage, col, flag, next }, name);
    assert.equal(lib.waits(m), lib.waits(full), name);
  }
  const noId = lib.cardModel(summaryOf(build({ "proposal.md": approved, "tasks.md": "- [x] first\n- [ ] second\n" })), null);
  assert.equal(noId.next, "/regent:apply login", "the first unchecked task has no id: no --tasks");
});

test("layersOf: tasks per layer in the order of first appearance, untagged as BE", () => {
  assert.deepEqual(lib.layersOf(lib.parseTasks(TASKS).list), [["DB", 1, 1], ["BE", 2, 2], ["FE", 0, 1]]);
  assert.deepEqual(lib.layersOf([]), []);
});

test("fileState: when the panel loads active/<dir>.js — first open, a new signature, a failed load", () => {
  const det = { sig: "1", files: [], commits: "" };
  assert.equal(lib.fileState(undefined, "1"), "load", "never loaded");
  assert.equal(lib.fileState(det, "1"), "ready");
  assert.equal(lib.fileState(det, "2"), "stale", "data.js names a new signature: show the old files, load the new");
  assert.equal(lib.fileState({ sig: "1", error: true }, "1"), "error", "the file of this signature did not load: no retry loop");
  assert.equal(lib.fileState({ sig: "1", error: true }, "2"), "load", "a new signature after a failed load: try again");
});

test("stageOf: the first unchecked task without an id gives no --tasks", () => {
  const m = build({ "proposal.md": approved, "tasks.md": "- [x] first\n- [ ] second\n" });
  assert.deepEqual([m.col, m.next], ["apply", "/regent:apply login"]);
});

test("waits and reason: what waits on the user, in the words of the action", () => {
  const flags = [
    [["warn", "incomplete"], true, ["warn", "No proposal yet", "finish or delete the change"]],
    [["you", "hotfix follow-up"], true, ["you", "Finish the hotfix", "root cause, regression test and artifacts are pending"]],
    [["you", "awaits your approval"], true, ["you", "Review the proposal", "and approve it or ask for changes"]],
    [["bad", "rejected"], true, ["bad", "Rejected", "archive it as abandoned or rework the proposal"]],
    [["warn", "Status: Parked"], true, ["warn", "Status: Parked", ""]],
    [["you", "unverified"], true, ["you", "Run verification", "all tasks are done"]],
    [["bad", "verification FAIL"], true, ["bad", "Verification failed", "fix the findings in verification.md"]],
    [["warn", "code moved after verification"], true, ["warn", "Code changed after verification", "verify again before archiving"]],
    [["ok", "verified"], false, null],
    [["muted", "abandoned"], false, null],
    [null, false, null],
  ];
  for (const [flag, w, r] of flags) {
    assert.equal(lib.waits({ flag }), w, String(flag));
    if (r) assert.deepEqual(lib.reason({ flag }), r);
  }
});

test("usageMap: runs per change with their model rows, totals, display strings", () => {
  const R = (id, ch, cmd, ver, start, active, prompts) => ["R", id, ch, cmd, ver, "sess", start, start + active, active, prompts].join(TAB);
  const M = (id, model, effort, agent, calls, tin, cw5, cw1, tcr, tout, cost) => ["M", id, model, effort, agent, calls, tin, cw5, cw1, tcr, tout, cost].join(TAB);
  const txt = [
    "P" + TAB + "2026-11-03",
    R("r2", "login", "/regent:apply", "1.5.0", 1790000000, 3700, 4),
    R("r1", "login", "/regent:propose", "1.4.0", 1780000000, 75, 2),
    R("r3", "other", "/regent:verify", "", 1785000000, 30, 1),
    M("r1", "claude-opus-4-8", "high", "main", 3, 1000, 200, 300, 2000000, 1500, 0.25),
    M("r2", "claude-opus-4-8", "high", "main", 5, 100, 0, 0, 0, 100, 1.5),
    M("r2", "claude-sonnet-5", "medium", "regent:backend-dev", 7, 10, 0, 0, 0, 10, 0.125),
    M("r3", "claude-mystery-1", "low", "main", 1, 5, 0, 0, 0, 5, -1),
    M("gone", "claude-opus-4-8", "high", "main", 9, 9, 9, 9, 9, 9, 9),
  ].join("\n");
  const u = lib.usageMap(txt);
  assert.deepEqual(Object.keys(u).sort(), ["login", "other"]);
  assert.deepEqual(u.login.total, { cost: 1.875, active: 3775, prompts: 6, calls: 15, tin: 1110, tcw: 500, tcr: 2000000, tout: 1610, runs: 2, regent: "1.4.0/1.5.0" });
  assert.deepEqual([u.login.asof, u.login.live], ["2026-11-03", true]);
  assert.deepEqual(u.login.runs.map(r => r.cmd), ["/regent:propose", "/regent:apply"], "oldest first");
  assert.deepEqual(u.login.runs[0], { start: lib.fdate(1780000000), cmd: "/regent:propose", ver: "1.4.0", active: "1m", prompts: 2, calls: 3, tin: "1k", tcw: "500", tcr: "2.0M", tout: "2k", cost: "$0.25" });
  assert.equal(u.login.runs[1].active, "1h 1m");
  assert.deepEqual(u.login.models.map(x => [x.cmd, x.model, x.agent, x.calls, x.cost]), [
    ["/regent:apply", "claude-opus-4-8", "main", 5, "$1.50"],
    ["/regent:propose", "claude-opus-4-8", "main", 3, "$0.25"],
    ["/regent:apply", "claude-sonnet-5", "regent:backend-dev", 7, "$0.13"],
  ], "costliest first");
  assert.deepEqual([u.other.runs[0].ver, u.other.runs[0].cost, u.other.models[0].cost, u.other.total.cost, u.other.total.regent], ["?", "$0.00 + ?", "?", 0, ""],
    "a model in no price list: cost unknown, not counted");
  assert.deepEqual(lib.usageMap(""), {});
  assert.deepEqual(lib.usageMap(undefined), {});
});

test("aggModels: one row per command, model, effort and agent; an unknown cost stays unknown", () => {
  const row = (calls, cost, agent) => ({ cmd: "a", model: "m", effort: "e", agent: agent || "x", calls, tin: calls, tcw: calls, tcr: calls, tout: calls, cost });
  assert.deepEqual(lib.aggModels([row(1, 1), row(2, 2)]).map(x => [x.calls, x.tin, x.cost]), [[3, 3, 3]]);
  assert.deepEqual(lib.aggModels([row(1, 1), row(2, -1), row(4, 0.5, "y")]).map(x => [x.agent, x.calls, x.cost]), [["y", 4, 0.5], ["x", 3, -1]]);
});

test("formatters: tokens, durations, dollars, dates, days", () => {
  assert.deepEqual([lib.fk(999), lib.fk(1500), lib.fk(2500000), lib.fk("x")], ["999", "2k", "2.5M", "0"]);
  assert.deepEqual([lib.fdur(59), lib.fdur(60), lib.fdur(3725), lib.fdur("")], ["59s", "1m", "1h 2m", "0s"]);
  assert.deepEqual([lib.fusd(1.005), lib.fusd("1.5"), lib.fusd(""), lib.fusd(null), lib.fusd("x")], ["$1.00", "$1.50", "?", "?", "?"]);
  assert.equal(lib.fdate(0), "1970-01-01 00:00");
  assert.equal(lib.fdate(1767225599), "2025-12-31 23:59", "UTC");
  assert.deepEqual([lib.fdate(1767225599, 0), lib.fdate(1767225599, 60), lib.fdate(1767225599, -300), lib.fdate(0, 330)],
    ["2025-12-31 23:59", "2026-01-01 00:59", "2025-12-31 18:59", "1970-01-01 05:30"], "minutes east of UTC");
  assert.deepEqual([lib.days("2026-01-01", "2026-01-11"), lib.days("2026-01-11", "2026-01-01"), lib.days("", "2026-01-01"), lib.days("2026-01-01", "soon")], [10, 0, null, null]);
  assert.deepEqual([lib.plural2(1, "run"), lib.plural2(2, "run")], ["1 run", "2 runs"]);
});

test("commitMap: lookup by the first 7 characters of the hash", () => {
  const c = lib.commitMap("abc1234def0" + TAB + "2026-10-02" + TAB + "feat: a" + TAB + "tab\n\nbroken line\n");
  assert.deepEqual(c.get("abc1234"), { date: "2026-10-02", subj: "feat: a" + TAB + "tab", full: "abc1234def0" });
  assert.deepEqual(c.get("abc1234def0"), { date: "2026-10-02", subj: "feat: a" + TAB + "tab", full: "abc1234def0" });
  assert.equal(c.get("fffffff"), undefined);
  assert.equal(c.get(""), undefined);
});

test("parseDecisions: rows of the decisions section only, legacy Polish heading", () => {
  assert.deepEqual(lib.parseDecisions(PROPOSAL), [
    { date: "2026-10-02", type: "DECISION", issue: "tokens", res: "JWT" },
    { date: "2026-10-03", type: "AMEND", issue: "scope", res: "no SSO" },
  ]);
  const t = "| Date | Type | Issue | Resolution |\n|---|---|---|---|\n| 2026-10-21 | DECYZJA | dump | `filter={\"language\":\"PL|EN\"}` and b \\| c |\n\n" +
    "| 2026-10-22 | ZAŁOŻENIE | later | appended after a blank line |\n\nAfter.\n";
  const dec = lib.parseDecisions("# P\n\n## Decyzje i założenia\n\n" + t);
  assert.deepEqual(dec.map(d => d.type), ["DECYZJA", "ZAŁOŻENIE"]);
  assert.equal(dec[0].res, "`filter={\"language\":\"PL|EN\"}` and b | c");
  assert.deepEqual(lib.parseDecisions("# P\n\n| 2026-10-21 | DECISION | a | b |\n"), []);
  assert.deepEqual(lib.parseDecisions("## Decisions and assumptions\n\n<!--\n| 2026-10-21 | DECISION | a | b |\n-->\n"), []);
});

test("cells: a | in code or escaped is content", () => {
  assert.deepEqual(lib.cells("| a | `x|y` | b \\| c |"), ["a", "`x|y`", "b | c"]);
  assert.deepEqual(lib.cells("| ``a|`b`` | |"), ["``a|`b``", ""]);
});

test("esc and md: file content cannot inject markup", () => {
  assert.equal(lib.esc(`<a href="x" onclick='y'>&</a>`), "&lt;a href=&quot;x&quot; onclick=&#39;y&#39;&gt;&amp;&lt;/a&gt;");
  const hostile = [
    "# <script>alert(1)</script>",
    "",
    "Text <img src=x onerror=alert(1)> and `<b>code</b>` and **<i>bold</i>**",
    "",
    "- item <svg onload=alert(1)>",
    "",
    "| <th> | b |",
    "|---|---|",
    "| <td onmouseover=x> | \"q\" |",
    "",
    "> quote <iframe>",
    "",
    "```",
    "</code></pre><script>alert(2)</script>",
    "```",
    "",
    "[link](javascript:alert(1)) [ok](https://example.com/?a=1&b=\"2) [rel](other.md)",
  ].join("\n");
  const out = lib.md(hostile);
  const tags = [...new Set([...out.matchAll(/<\/?([a-zA-Z0-9]+)/g)].map(m => m[1]))].sort();
  assert.deepEqual(tags, ["a", "blockquote", "code", "h1", "li", "p", "pre", "strong", "table", "tbody", "td", "th", "thead", "tr", "ul"]);
  assert.ok(!/<(script|img|svg|iframe|i|b)[\s>]/.test(out), out);
  assert.ok(!/javascript:/.test(out.replace(/javascript:alert\(1\)/, "")) && !/href="javascript/.test(out), "only http(s) links become anchors");
  assert.ok(out.includes('<a href="https://example.com/?a=1&amp;b=&quot;2" target="_blank" rel="noopener noreferrer">ok</a>'), out);
  assert.ok(out.includes("<h1>&lt;script&gt;alert(1)&lt;/script&gt;</h1>"));
  assert.ok(out.includes("<pre><code>&lt;/code&gt;&lt;/pre&gt;&lt;script&gt;alert(2)&lt;/script&gt;</code></pre>"));
  assert.ok(out.includes("<code>&lt;b&gt;code&lt;/b&gt;</code>"));
});

test("md: Commit HEAD hash links through the commit callback — plain, bold, per section; text without it, in code, or when not hex", () => {
  const link = (h) => `<a class="cm" href="https://g.example/c/${h}">${h}</a>`;
  const sha = "8501e04d";
  assert.equal(lib.md("Verdict: PASS\nCommit HEAD: " + sha, 0, link), `<p>Verdict: PASS<br>Commit HEAD: ${link(sha)}</p>`);
  assert.equal(lib.md("**Commit HEAD:** " + sha, 0, link), `<p><strong>Commit HEAD:</strong> ${link(sha)}</p>`);
  const sec = lib.md("## Run 1 — 2026-11-10\n\nCommit HEAD: aaaaaaa\n\n## Re-verify 2 — 2026-11-19\n\nCommit HEAD: bbbbbbbb", 1, link);
  assert.equal(sec.split('class="cm"').length - 1, 2);
  assert.ok(sec.includes('data-line="3"'));
  assert.equal(lib.md("> Commit HEAD: " + sha, 0, link), `<blockquote><p>Commit HEAD: ${link(sha)}</p></blockquote>`);
  // no callback, or no address (callback gives ""): unchanged text
  assert.equal(lib.md("Commit HEAD: " + sha), `<p>Commit HEAD: ${sha}</p>`);
  assert.equal(lib.md("Commit HEAD: " + sha, 0, () => ""), `<p>Commit HEAD: ${sha}</p>`);
  // fenced code, code span, non-hex, too short, hash inside other text stay text
  assert.equal(lib.md("```\nCommit HEAD: " + sha + "\n```", 0, link), `<pre><code>Commit HEAD: ${sha}</code></pre>`);
  assert.equal(lib.md("Commit HEAD: `" + sha + "`", 0, link), `<p>Commit HEAD: <code>${sha}</code></p>`);
  for (const bad of ["zzzzzzz", "abc123", "<script>", "8501e04dx"]) {
    assert.ok(!lib.md("Commit HEAD: " + bad, 0, link).includes("<a "), bad);
  }
  assert.ok(!lib.md("See Commit HEAD: " + sha, 0, link).includes("<a "));
});

test("md: blocks — headings, paragraphs, lists, checkboxes, rules, quotes, code, comments", () => {
  assert.equal(lib.md("## Title\n\none line\nwraps here\n\n---\n"), "<h2>Title</h2>\n<p>one line wraps here</p>\n<hr>");
  assert.equal(lib.md("Verdict: FAIL\nDate: 2026-10-22\nCommit HEAD: abc"), "<p>Verdict: FAIL<br>Date: 2026-10-22<br>Commit HEAD: abc</p>");
  assert.equal(lib.md("- [x] done\n- [ ] open\n  continued\n  - nested"),
    '<ul><li class="chk x" style="--ind:0"><span class="cb">✓</span>done</li><li class="chk" style="--ind:0"><span class="cb"></span>open continued</li><li style="--ind:1">nested</li></ul>');
  assert.equal(lib.md("1. one\n2) two"), '<ol><li style="--ind:0"><span class="num">1.</span>one</li><li style="--ind:0"><span class="num">2)</span>two</li></ol>');
  assert.equal(lib.md("> quoted\n> more"), "<blockquote><p>quoted more</p></blockquote>");
  assert.equal(lib.md("~~~\n# not a heading\n~~~"), "<pre><code># not a heading</code></pre>");
  assert.equal(lib.md("before\n<!-- hidden\n# gone -->\nafter\r\n"), "<p>before</p>\n<p>after</p>");
  assert.equal(lib.md(""), "");
  assert.equal(lib.md(undefined), "");
});

test("md with a first line: every block carries its source line — comments, quotes, tables, lists and code included", () => {
  const src = "# Title\n\nfirst para\nsecond line\n<!-- a\ncomment\n-->\nafter\n\n- one\n  more\n- two\n\n> q1\n>\n> q2\n\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\n```\ncode\n```\n";
  const out = lib.md(src, 1);
  const lines = [...out.matchAll(/<(\w+)[^>]*? data-line="(\d+)"/g)].map(m => m[1] + m[2]);
  assert.deepEqual(lines, ["h11", "p3", "p8", "li10", "li12", "blockquote14", "p14", "p16", "table18", "tr20", "tr21", "pre23"]);
  assert.equal(lib.md(src).includes("data-line"), false, "without a first line no attribute");
  assert.equal(lib.md(src).replace(/ data-line="\d+"/g, ""), lib.md(src, 1).replace(/ data-line="\d+"/g, ""), "the same HTML otherwise");
  assert.ok(lib.md("x", 10).startsWith('<p data-line="10">'), "a first line other than 1 shifts every number");
  assert.deepEqual(lib.stripCommentsMap("a<!-- x\ny -->b\nc").map, [1, 3]);
});

test("blockAt: the innermost block with the greatest source line at or before the hit; -1 before the first", () => {
  const lines = [1, 3, 9, 15, 15, 17, 19, 21];
  assert.equal(lib.blockAt(lines, 4), 1, "line 4 is in the paragraph that starts at 3");
  assert.equal(lib.blockAt(lines, 15), 4, "the paragraph inside the quote, not the quote");
  assert.equal(lib.blockAt(lines, 16), 4);
  assert.equal(lib.blockAt(lines, 99), 7);
  assert.equal(lib.blockAt([5, 7], 2), -1);
  assert.equal(lib.blockAt([], 2), -1);
});

test("md: tables — a | in code is content, a blank line inside a table continues it", () => {
  const t = "| Date | Type | Issue | Resolution |\n|---|---|---|---|\n| 2026-10-21 | DECYZJA | dump | `filter={\"language\":\"PL|EN\"}` and b \\| c |\n\n" +
    "| 2026-10-22 | ZAŁOŻENIE | later | appended after a blank line |\n\nAfter.\n";
  const out = lib.md(t);
  const widths = [...out.matchAll(/<tr>(.*?)<\/tr>/g)].map(m => (m[1].match(/<t[dh][ >]/g) || []).length);
  assert.deepEqual(widths, [4, 4, 4]);
  assert.ok(!/<p>\|/.test(out), out);
  assert.ok(/class="nw">2026-10-21/.test(out), "a short cell without spaces does not wrap");
  assert.ok(out.endsWith("<p>After.</p>"));
  const two = lib.md("| a |\n|---|\n| 1 |\n\n| b |\n|---|\n| 2 |\n");
  assert.equal((two.match(/<table>/g) || []).length, 2, "a new header after a blank line starts a new table");
});

test("inline: bold around code, code is not formatted, references, long code wraps", () => {
  assert.equal(lib.inline("**Library (`lib/`):**"), "<strong>Library (<code>lib/</code>):</strong>");
  assert.equal(lib.inline("`**not bold** T-1`"), "<code>**not bold** T-1</code>");
  assert.equal(lib.inline("`fix/SHERPA-6057-table`"), "<code>fix/<wbr>SHERPA-<wbr>6057-<wbr>table</code>");
  assert.equal(lib.inline("an *emphasis* and 2 * 3 * 4"), "an <em>emphasis</em> and 2 * 3 * 4");
  assert.equal(lib.inline("REQ-001/AC-2, INV-3 and T-04"), '<span class="ref">REQ-001/AC-2</span>, <span class="ref">INV-3</span> and <span class="ref">T-04</span>');
});

test("firstHeading and stripComments", () => {
  assert.equal(lib.firstHeading(PROPOSAL), "Let users log in");
  assert.equal(lib.firstHeading("### Summary\n\n<!-- hint -->\n| a |\n"), "");
  assert.equal(lib.firstHeading(""), "");
  assert.equal(lib.stripComments("a<!-- x\ny -->b<!--z-->c"), "abc");
});

test("local time: run times in the browser's time zone, usage.md times (UTC) converted", () => {
  assert.deepEqual([lib.localTime("2026-10-01 23:30", 120), lib.localTime("2026-10-01 00:10", -60), lib.localTime("2026-10-01 10:00", 0)],
    ["2026-10-02 01:30", "2026-09-30 23:10", "2026-10-01 10:00"]);
  assert.deepEqual([lib.localTime("2026-10-01"), lib.localTime(""), lib.localTime(undefined)], ["2026-10-01", "", undefined], "not a run time: unchanged");
  const tz = process.env.TZ;
  try {
    process.env.TZ = "Asia/Kolkata";
    assert.equal(lib.fdate(0), "1970-01-01 05:30", "without an offset: the zone of the browser");
    assert.equal(lib.localTime("2026-10-01 10:00"), "2026-10-01 15:30");
    process.env.TZ = "America/New_York";
    assert.equal(lib.fdate(1784000000), lib.fdate(1784000000, -240), "daylight saving time of that date");
    assert.equal(lib.fdate(1767225599), lib.fdate(1767225599, -300));
    const md = "| Started | Command | Regent | Active | Prompts | Calls | Input | Cache wr. | Cache rd. | Output | Cost |\n|---|---|---|---|---|---|---|---|---|---|---|\n" +
      "| 2026-01-05 03:00 | `/regent:apply` | 1.4.0 | 5m | 2 | 10 | 1k | 2k | 3k | 4k | $0.50 |\n";
    assert.equal(lib.usageFromMd(md).runs[0].start, "2026-01-04 22:00", "usage.md keeps UTC, the panel shows local time");
  } finally { process.env.TZ = tz; }
});

const R11 = (id, ch, cmd, start, end, agent) => ["R", id, ch, cmd, "1.5.0", "sess", start, end, end - start, 1].concat(agent === undefined ? [] : [agent]).join(TAB);
test("usageMap: the latest run of a change — by its last call — with the agent of that call", () => {
  const u = lib.usageMap([R11("a", "login", "/regent:apply", 1000, 5000, "regent:backend-dev"), R11("b", "login", "/regent:verify", 2000, 3000, "main")].join("\n"));
  assert.deepEqual(u.login.latest, { cmd: "/regent:apply", start: 1000, end: 5000, agent: "regent:backend-dev" });
  assert.deepEqual(u.login.runs.map(r => r.cmd), ["/regent:apply", "/regent:verify"], "the runs stay oldest first");
  assert.equal(lib.usageMap(R11("c", "x", "/regent:apply", 1000, 2000)).x.latest.agent, "", "a record without the agent column (cache of an older version)");
});

test("usageMap: an R record repeated is one run with its calls, not a second one with none", () => {
  const M = ["M", "a", "claude-opus-5-5", "high", "main", 45, 1, 0, 0, 0, 1, 1.9, 0].join(TAB);
  const u = lib.usageMap([R11("a", "login", "/regent:apply", 1000, 2020, "main"), R11("a", "login", "/regent:apply", 1000, 2020, "main"), M].join("\n")).login;
  assert.deepEqual(u.runs.map(r => [r.calls, r.cost]), [[45, "$1.90"]]);
  assert.deepEqual([u.total.runs, u.cmds], [1, [["apply", 1, 1.9]]]);
});

test("liveRun: a run is live while its last call is younger than LIVE_SECS, against the given clock", () => {
  const u = { latest: { cmd: "/regent:apply", start: 1000, end: 1180, agent: "regent:backend-dev" } };
  assert.deepEqual(lib.liveRun(u, 1200 * 1000), { cmd: "apply", secs: 200, agent: "regent:backend-dev", text: "apply · running 3m · regent:backend-dev" });
  assert.equal(lib.liveRun(u, (1180 + lib.LIVE_SECS - 1) * 1000).cmd, "apply", "59 s after the last call");
  assert.equal(lib.liveRun(u, (1180 + lib.LIVE_SECS) * 1000), null, "stale by itself when the builds stop");
  assert.equal(lib.liveRun(u, 900 * 1000), null, "a clock far behind the data is no proof of a live run");
  const main = { latest: { cmd: "/regent:verify", start: 1190, end: 1195, agent: "main" } };
  assert.equal(lib.liveRun(main, 1200 * 1000).text, "verify · running <1m", "the main session names no agent; under a minute");
  assert.equal(lib.liveRun({ latest: { cmd: "/regent:apply", start: 1230, end: 1230, agent: "" } }, 1200 * 1000).secs, 0, "a clock a little behind: no negative time");
  assert.deepEqual([lib.liveRun(null, 0), lib.liveRun({ total: {} }, 0), lib.liveRun({ latest: { end: 0 } }, 0)], [null, null, null]);
});

test("idle: whole days since the last commit by the browser calendar, the threshold and the warning", () => {
  const now = new Date(2026, 10, 17, 9, 30).getTime();  // local time: the same calendar day in any zone
  assert.deepEqual([lib.idleDays("2026-11-17", now), lib.idleDays("2026-11-16", now), lib.idleDays("2026-11-10", now), lib.idleDays("2026-10-31", now)], [0, 1, 7, 17]);
  assert.deepEqual([lib.idleDays("2026-11-20", now), lib.idleDays("", now), lib.idleDays(undefined, now), lib.idleDays("[YYYY-MM-DD]", now)], [0, null, null, null]);
  assert.equal(lib.idleInfo("2026-11-17", now, 7), null, "a commit today: not idle");
  assert.deepEqual(lib.idleInfo("2026-11-16", now, 7), { days: 1, text: "idle 1 day", warn: false });
  assert.deepEqual(lib.idleInfo("2026-11-10", now, 7), { days: 7, text: "idle 7 days", warn: true }, "the warning from the threshold on");
  assert.equal(lib.idleInfo("2026-11-10", now, 0).warn, false, "threshold 0: no warning");
  assert.equal(lib.idleInfo("", now, 7), null);
  assert.deepEqual([lib.idleThreshold(7), lib.idleThreshold("3"), lib.idleThreshold(0), lib.idleThreshold(undefined), lib.idleThreshold("x"), lib.idleThreshold(-2)], [7, 3, 0, 7, 7, 7]);
  assert.equal(lib.IDLE_DAYS, 7);
});

test("activity: the newest of the last commit, the newest file and the last run — by the browser calendar", () => {
  const t = (y, mo, d, h) => Date.UTC(y, mo - 1, d, h || 12) / 1000;
  const m = (updated, touched, end) => ({ c: { updated, touched }, usage: end === undefined ? null : { latest: { end } } });
  assert.deepEqual(lib.activity(m("2026-11-10", t(2026, 11, 3), t(2026, 11, 1))), { date: "2026-11-10", what: "commit" });
  assert.deepEqual(lib.activity(m("", t(2026, 11, 12, 23))), { date: "2026-11-12", what: "file edit" }, "ai/ not committed: the newest file");
  assert.deepEqual(lib.activity(m("2026-11-10", t(2026, 11, 3), t(2026, 11, 14))), { date: "2026-11-14", what: "run" });
  assert.deepEqual(lib.activity(m("2026-11-10", t(2026, 11, 10), t(2026, 11, 10))), { date: "2026-11-10", what: "commit" }, "a tie: the first of commit, file edit, run");
  assert.deepEqual([lib.activity(m("", 0)), lib.activity(m("[YYYY-MM-DD]", "x", 0)), lib.activity({}), lib.activity(null)], [null, null, null, null]);
  // the card and the panel model of one change: the same activity (the summary and the usage both carry it)
  const files = { "proposal.md": PROPOSAL, "tasks.md": TASKS }, live = { latest: { end: t(2026, 10, 20) } };
  const full = build(files, { updated: "", touched: t(2026, 10, 8) }, live);
  const card = lib.cardModel(summaryOf(full, { updated: "", touched: t(2026, 10, 8) }), live);
  assert.deepEqual(lib.activity(card), lib.activity(full));
  assert.deepEqual(lib.activity(full), { date: "2026-10-20", what: "run" });
  // idle from it: 7 days after a file edit warns at the default threshold
  const now = Date.UTC(2026, 10, 17, 9, 30);
  assert.deepEqual(lib.idleInfo(lib.activity(m("", t(2026, 11, 10))).date, now, 7), { days: 7, text: "idle 7 days", warn: true });
});

test("sortLane: what waits first by default, the longest idle first on request", () => {
  const now = new Date(2026, 10, 17, 12).getTime();
  const c = (name, updated, flag) => ({ name, flag, c: { updated } });
  const items = [c("b", "2026-11-15"), c("a", "2026-11-01"), c("w", "2026-11-16", ["you", "unverified"]), c("n", ""), c("z", "2026-11-01")];
  assert.deepEqual(lib.sortLane(items, "", now).map(m => m.name), ["w", "a", "b", "n", "z"]);
  assert.deepEqual(lib.sortLane(items, "idle", now).map(m => m.name), ["a", "z", "b", "w", "n"], "no commit date last");
  assert.deepEqual(items.map(m => m.name), ["b", "a", "w", "n", "z"], "the lane itself is not reordered");
});

test("boardTitle and faviconHref: the count of changes waiting on you in the tab", () => {
  assert.deepEqual([lib.boardTitle("shop", 2), lib.boardTitle("shop", 0), lib.boardTitle("", 1), lib.boardTitle(undefined, 0)],
    ["(2) Regent board · shop", "Regent board · shop", "(1) Regent board", "Regent board"]);
  const on = lib.faviconHref(true), off = lib.faviconHref(false);
  assert.ok(on.startsWith("data:image/svg+xml,") && off.startsWith("data:image/svg+xml,"), "inline: no file, works from file://");
  const svg = (h) => decodeURIComponent(h.slice(19));
  assert.ok(/<circle/.test(svg(on)) && !/<circle/.test(svg(off)), "the dot only when something waits");
  assert.ok(/^<svg xmlns="http:\/\/www\.w3\.org\/2000\/svg"/.test(svg(on)));
});

// ---------- overlap (sdd-check.sh overlap, cached by scripts/dashboard.sh) ----------
test("overlapInfo: the chip of a card names the other changes; nothing without an overlap", () => {
  assert.equal(lib.overlapInfo([]), null);
  assert.equal(lib.overlapInfo(undefined), null);
  assert.equal(lib.overlapInfo("x"), null);
  // the summary of data.js: per other change its name and count — the card without the file
  const card = lib.overlapInfo([["sso", 2]]);
  assert.deepEqual(card, { text: "overlaps sso", title: "sso: 2 shared items", list: [{ name: "sso", n: 2, items: [], more: 2 }] });
  // with the lists of active/<dir>.js: the items (the panel, the card's tooltip once the file is loaded)
  const lists = [["sso", ["REQ-001", "src/auth/login.ts"], 2]];
  const one = lib.overlapInfo([["sso", 2]], lists);
  assert.deepEqual(one, { text: "overlaps sso", title: "sso: REQ-001, src/auth/login.ts", list: [{ name: "sso", n: 2, items: ["REQ-001", "src/auth/login.ts"], more: 0 }] });
  assert.deepEqual(lib.overlapInfo(lists), one, "a summary of a board built before the lists moved still lists its items");
  const two = lib.overlapInfo([["sso", 1], ["pay", 9]], [["sso", ["REQ-001"], 1], ["pay", ["a.ts", "b.ts"], 9]]);
  assert.equal(two.text, "overlaps sso, pay");
  assert.equal(two.title, "sso: REQ-001; pay: a.ts, b.ts and 7 more");
  assert.equal(two.list[1].more, 7);
  assert.equal(lib.overlapInfo([["sso", 1], ["pay", 9]], [["sso", ["REQ-001"], 1]]).title, "sso: REQ-001; pay: 9 shared items", "a change the lists miss: its count");
  assert.equal(lib.overlapInfo([["a", 1], ["b", 1], ["c", 1]]).text, "overlaps a and 2 more");
  assert.deepEqual(lib.overlapInfo([["a"], null, []]).list, [{ name: "a", n: 0, items: [], more: 0 }], "a damaged entry is dropped, a short one still names the change");
  assert.equal(lib.overlapInfo([["a"]]).title, "a");
});

test("overlap: the card and the panel model carry the same chip; it is no stage and does not wait on the user", () => {
  const files = { "proposal.md": PROPOSAL, "tasks.md": TASKS };
  const ov = [["sso", 2]], lists = [["sso", ["REQ-001", "<img src=x>"], 2]];
  const full = build(files, { overlap: ov, overlaps: lists }), card = lib.cardModel(summaryOf(full, { overlap: ov }), null), clean = build(files);
  // the same chip and counts; the items only where active/<dir>.js is loaded
  assert.equal(card.overlap.text, full.overlap.text);
  assert.deepEqual(card.overlap.list.map(x => [x.name, x.n]), full.overlap.list.map(x => [x.name, x.n]));
  assert.equal(card.overlap.text, "overlaps sso");
  assert.deepEqual(card.overlap.list[0].items, []);
  assert.deepEqual(lib.overlapInfo(ov, lists), full.overlap, "the card's tooltip once the file is loaded: the panel's list");
  assert.equal(full.overlap.list[0].items[1], "<img src=x>", "raw in the model: the page escapes it");
  assert.equal(clean.overlap, null);
  assert.equal(lib.cardModel(summaryOf(clean), null).overlap, null);
  assert.deepEqual([full.stage, full.col, full.flag, full.next, lib.waits(full)], [clean.stage, clean.col, clean.flag, clean.next, lib.waits(clean)]);
});

// ---------- cycle time per stage ----------
const COMMITS = lib.commitMap(["abc1234aaaa\t2026-10-04\tfeat: users table", "def5678def0\t2026-10-09\tfeat: login"].join("\n"));
const NOW = Date.UTC(2026, 9, 25, 12);  // 2026-10-25
const DONE = TASKS.replace("- [ ] T-04", "- [x] T-04");
const PASSED = VERIFICATION.replace("Verdict: FAIL", "Verdict: PASS");
const steps = (c) => c.steps.map(s => [s.label, s.from, s.to, s.days, s.open]);
const cycle = (files, over, commits, now) => lib.cycleTimes(lib.model(change(files, over), commits || COMMITS, null), now || NOW);
test("cycleTimes: propose → first task commit → last task commit → verification → archive, in days", () => {
  const c = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED }, { place: "archive", archived: "2026-10-22" });
  assert.deepEqual(steps(c), [
    ["Propose", "2026-10-01", "2026-10-04", 3, false],
    ["Apply", "2026-10-04", "2026-10-09", 5, false],
    ["Verify", "2026-10-09", "2026-10-20", 11, false],
    ["Close", "2026-10-20", "2026-10-22", 2, false],
  ]);
  assert.deepEqual([c.total, c.open, c.text], [21, false, "21 days"]);
  assert.deepEqual(c.steps.map(s => s.text), ["3 days", "5 days", "11 days", "2 days"]);
  assert.deepEqual(lib.CYCLE_STEPS.map(([id]) => id), ["propose", "apply", "verify", "close"]);
  assert.ok(lib.CYCLE_STEPS.every(([id, label]) => lib.COLUMNS.find(x => x.id === id).label === label), "the labels of the board columns");
});

test("cycleTimes: an active change — the step it is at runs until today; later steps have no time yet", () => {
  // tasks left: Apply is open although commits exist
  const c = cycle({ "proposal.md": PROPOSAL, "tasks.md": TASKS });
  assert.deepEqual(steps(c), [
    ["Propose", "2026-10-01", "2026-10-04", 3, false],
    ["Apply", "2026-10-04", "", 21, true],
    ["Verify", "", "", null, false],
    ["Close", "", "", null, false],
  ]);
  assert.deepEqual([c.total, c.open, c.text], [24, true, "24 days so far"]);
  assert.deepEqual([c.steps[1].text, c.steps[2].text], ["21 days so far", ""]);
  // approved, nothing committed yet: Propose is open
  const p = cycle({ "proposal.md": PROPOSAL }, null, lib.commitMap(""));
  assert.deepEqual(steps(p).slice(0, 2), [["Propose", "2026-10-01", "", 24, true], ["Apply", "", "", null, false]]);
  // all tasks done, not verified: Verify is open; a failed verification keeps it open
  const v = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE });
  assert.deepEqual(steps(v).slice(2), [["Verify", "2026-10-09", "", 16, true], ["Close", "", "", null, false]]);
  const f = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": VERIFICATION });
  assert.deepEqual(steps(f).slice(2), [["Verify", "2026-10-09", "", 16, true], ["Close", "", "", null, false]]);
  // verified: Close is open from the verification Date
  const cl = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED });
  assert.deepEqual(steps(cl).slice(2), [["Verify", "2026-10-09", "2026-10-20", 11, false], ["Close", "2026-10-20", "", 5, true]]);
  assert.equal(cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED }, null, null, Date.UTC(2026, 9, 21, 12)).steps[3].text, "1 day so far");
  // today by the calendar of the browser: 23:30 UTC on 2026-10-20 is already 2026-10-21 in Warsaw
  process.env.TZ = "Europe/Warsaw";
  try { assert.equal(cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED }, null, null, Date.UTC(2026, 9, 20, 23, 30)).steps[3].days, 1); }
  finally { process.env.TZ = "UTC"; }
});

test("cycleTimes: dates that are missing or out of order — a step without both ends has no time, never a negative one", () => {
  assert.equal(cycle({ "tasks.md": "- [ ] T-01: x" }, null, lib.commitMap("")), null, "no date at all: nothing to show");
  // no Created: the steps after the first commit still count, the total does not
  const noCreated = cycle({ "proposal.md": approved, "tasks.md": DONE, "verification.md": PASSED }, { place: "archive", archived: "2026-10-22" });
  assert.deepEqual(steps(noCreated).map(s => s[3]), [null, 5, 11, 2]);
  assert.deepEqual([noCreated.total, noCreated.text], [null, ""]);
  // commits unknown to git (rewritten history): no step around the task commits
  const noCommits = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED }, { place: "archive", archived: "2026-10-22" }, lib.commitMap(""));
  assert.deepEqual(steps(noCommits).map(s => s[3]), [null, null, null, 2]);
  assert.equal(noCommits.total, 21);
  // a verification Date before the last task commit: 0, not negative
  const early = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED.replace("Date: 2026-10-20", "Date: 2026-10-07") });
  assert.equal(early.steps[2].days, 0);
  // a Date that is no date: Close is open without a start, so it has no time
  const junk = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED.replace("Date: 2026-10-20", "Date: soon") });
  assert.deepEqual(steps(junk).slice(2), [["Verify", "2026-10-09", "", null, false], ["Close", "", "", null, true]]);
  // archived without a date prefix: no Close time, no total
  const undated = cycle({ "proposal.md": PROPOSAL, "tasks.md": DONE, "verification.md": PASSED }, { place: "archive", archived: "" });
  assert.deepEqual([undated.steps[3].days, undated.total, undated.open], [null, null, false]);
  // an abandoned change, archived from the proposal stage: the total only
  const ab = cycle({ "proposal.md": PROPOSAL.replace("`Approved`", "Abandoned") }, { place: "archive", archived: "2026-10-03" }, lib.commitMap(""));
  assert.deepEqual([steps(ab).map(s => s[3]), ab.total, ab.open], [[null, null, null, null], 2, false]);
});

// ---------- subagent budget (context/sdd.md → Subagent budget) ----------
const RB = (id, ch, cmd, start) => ["R", id, ch, cmd, "1.5.0", "sess", start, start + 10, 10, 1, "main"].join(TAB);
// an M record of usage.sh --tsv; runs undefined = a record without the column, "-" = a session it could not count
const MB = (id, agent, calls, runs) => ["M", id, "claude-opus-5-5", "high", agent, calls, 1, 0, 0, 0, 1, 0.01].concat(runs === undefined ? [] : [runs]).join(TAB);
test("usageMap: agent runs per command and agent from the last column of the M records", () => {
  const u = lib.usageMap([
    RB("p", "login", "/regent:propose", 100), MB("p", "main", 3, 0), MB("p", "regent:spec-writer", 9, 1), MB("p", "regent:architect", 4, 1),
    RB("a1", "login", "/regent:apply", 200), MB("a1", "regent:backend-dev", 5, 2), MB("a1", "regent:backend-dev", 1, 0),
    RB("a2", "login", "/regent:apply", 300), MB("a2", "regent:backend-dev", 2, 1),
    RB("v", "login", "/regent:verify", 400), MB("v", "main", 2, 0),
  ].join("\n")).login;
  assert.deepEqual(u.agents, [
    { cmd: "/regent:propose", agent: "regent:spec-writer", runs: 1 }, { cmd: "/regent:propose", agent: "regent:architect", runs: 1 },
    { cmd: "/regent:apply", agent: "regent:backend-dev", runs: 3 },
  ]);
  assert.deepEqual([u.agentsKnown, u.agentsPartial], [true, false]);
  assert.equal(u.total.calls, 26, "calls stay calls");
  // a session parsed by an older usage.sh ("-", or no column): its run is not counted — never as 0
  const old = lib.usageMap([RB("a", "x", "/regent:apply", 100), MB("a", "regent:backend-dev", 4, "-"), RB("b", "x", "/regent:verify", 200), MB("b", "regent:qa-engineer", 1, 1)].join("\n")).x;
  assert.deepEqual([old.agentsKnown, old.agentsPartial, old.agents], [true, true, [{ cmd: "/regent:verify", agent: "regent:qa-engineer", runs: 1 }]]);
  const none = lib.usageMap([RB("a", "x", "/regent:apply", 100), MB("a", "regent:backend-dev", 4)].join("\n")).x;
  assert.deepEqual([none.agentsKnown, none.agentsPartial, none.agents], [false, false, []]);
  const main = lib.usageMap([RB("a", "x", "/regent:apply", 100), MB("a", "main", 4)].join("\n")).x;
  assert.deepEqual([main.agentsKnown, main.agents], [true, []], "no subagent call: no agent run, whatever the cache");
});

test("BUDGET: the ceilings of context/sdd.md per size — the high end per command, the whole cycle last", () => {
  assert.deepEqual(Object.keys(lib.BUDGET), ["S", "M", "L"]);
  for (const b of Object.values(lib.BUDGET)) assert.deepEqual(Object.keys(b), ["propose", "apply", "verify", "archive", "cycle"]);
  assert.deepEqual([lib.BUDGET.S.cycle, lib.BUDGET.M.cycle, lib.BUDGET.L.cycle], [8, 11, 18]);
});

test("budgetInfo: agent runs per command against the ceiling of the size; over the ceiling warns", () => {
  const u = (agents, runs, more) => Object.assign({ agents, agentsKnown: true, agentsPartial: false, runs: runs.map(cmd => ({ cmd })) }, more);
  const ag = (cmd, agent, runs) => ({ cmd: "/regent:" + cmd, agent, runs });
  const b = lib.budgetInfo(u([ag("propose", "regent:spec-writer", 1), ag("propose", "regent:architect", 1), ag("apply", "regent:backend-dev", 3), ag("apply", "regent:dba", 1), ag("bugfix", "regent:backend-dev", 2)],
    ["/regent:propose", "/regent:apply", "/regent:apply", "/regent:verify", "/regent:bugfix"]), "M");
  assert.deepEqual(b.rows.map(r => [r.cmd, r.runs, r.max, r.over, r.agents]), [
    ["propose", 2, 3, false, "spec-writer 1, architect 1"],
    ["apply", 4, 3, true, "backend-dev 3, dba 1"],
    ["verify", 0, 4, false, ""],
    ["bugfix", 2, null, false, "backend-dev 2"],
  ]);
  assert.deepEqual([b.size, b.total, b.cycle, b.over, b.warn, b.partial], ["M", 6, 11, false, true, false]);
  assert.equal(b.text, "6 agent runs in the cycle, ceiling 11 for size M");
  assert.deepEqual(b.warnings, ["/regent:apply: 4 agent runs, ceiling 3 for size M"]);
  // the whole cycle over its ceiling
  const s = lib.budgetInfo(u([ag("archive", "a", 1), ag("propose", "a", 3), ag("apply", "a", 1), ag("verify", "a", 3), ag("propose", "b", 1)], []), "S");
  assert.deepEqual([s.total, s.cycle, s.over, s.warn], [9, 8, true, true]);
  assert.deepEqual(s.warnings, ["/regent:propose: 4 agent runs, ceiling 3 for size S", "Whole cycle: 9 agent runs, ceiling 8 for size S"]);
  assert.deepEqual(s.rows.map(r => r.cmd), ["propose", "apply", "verify", "archive"], "the commands of the cycle in its order");
  // at the ceiling is within it; one run reads "1 agent run"
  const ok = lib.budgetInfo(u([ag("apply", "regent:backend-dev", 1)], ["/regent:apply"]), "S");
  assert.deepEqual([ok.warn, ok.warnings, ok.text], [false, [], "1 agent run in the cycle, ceiling 8 for size S"]);
  // no size stated (or not S/M/L): the counts without a ceiling
  const ns = lib.budgetInfo(u([ag("apply", "a", 9)], ["/regent:apply"]), "");
  assert.deepEqual([ns.size, ns.cycle, ns.warn, ns.rows[0].max, ns.text], ["", null, false, null, "9 agent runs in the cycle; tasks.md states no size, so no ceiling"]);
  assert.equal(lib.budgetInfo(u([ag("apply", "a", 9)], []), "XL").size, "");
  assert.equal(lib.budgetInfo(u([], ["/regent:apply"], { agentsPartial: true }), "M").partial, true);
  // nothing counted, or usage without agent runs (usage.md): no budget
  assert.equal(lib.budgetInfo(u([], ["/regent:apply"], { agentsKnown: false }), "M"), null);
  assert.equal(lib.budgetInfo(null, "M"), null);
  assert.equal(lib.budgetInfo(lib.usageFromMd("| Cost USD | 1 |\n"), "M"), null, "usage.md has no agent runs");
});

test("usageFromMd: the Agent runs section of usage.md — the subagent budget of an archived change", () => {
  const head = "| Field | Value |\n|---|---|\n| Cost USD | 1 |\n| Runs | 2 |\n\n## Runs\n\n| Command | Regent | Prompts | Calls | Input | Cache write | Cache read | Output | Cost |\n|---|---|---|---|---|---|---|---|---|\n" +
    "| `/regent:apply` | 1.5.0 | 1 | 2 | 1k | 0 | 0 | 1k | $0.50 |\n\n## By model, effort and agent\n\n| Command | Model | Effort | Agent | Calls | Input | Cache write | Cache read | Output | Cost |\n|---|---|---|---|---|---|---|---|---|---|\n" +
    "| `/regent:apply` | claude-opus-5-5 | high | regent:backend-dev | 2 | 1k | 0 | 0 | 1k | $0.50 |\n";
  const sec = "\n## Agent runs\n\nSubagents launched per command, each counted once per run however often it was resumed.\n";
  const table = "\n| Command | Agent | Runs |\n|---------|-------|------|\n| `/regent:propose` | regent:architect | 1 |\n| `/regent:apply` | regent:backend-dev | 4 |\n";
  const u = lib.usageFromMd(head + sec + table);
  assert.deepEqual(u.agents, [{ cmd: "/regent:propose", agent: "regent:architect", runs: 1 }, { cmd: "/regent:apply", agent: "regent:backend-dev", runs: 4 }]);
  assert.deepEqual([u.agentsKnown, u.agentsPartial, u.models.length], [true, false, 1], "the 3-cell rows are not model rows");
  const b = lib.budgetInfo(u, "S");
  assert.deepEqual(b.rows.map(r => [r.cmd, r.runs, r.max, r.over]), [["propose", 1, 3, false], ["apply", 4, 1, true]]);
  assert.deepEqual([b.total, b.warn, b.partial], [5, true, false]);
  assert.equal(lib.budgetChip({ usage: u, size: "S" }).cmds[0], "/regent:apply");
  const part = lib.usageFromMd(head + sec + "Lower bound: 1 of 2 runs were measured before agent runs were counted.\n" + table);
  assert.equal(lib.budgetInfo(part, "S").partial, true);
  const none = lib.usageFromMd(head + sec + "\nNo run launched a subagent.\n");
  assert.deepEqual([none.agentsKnown, none.agents, lib.budgetInfo(none, "M").total], [true, [], 0]);
  const old = lib.usageFromMd(head);
  assert.deepEqual([old.agentsKnown, old.agents, lib.budgetInfo(old, "M")], [false, [], null], "a usage.md without the section: no budget");
  // a Lower bound line outside the section does not count
  assert.equal(lib.usageFromMd("Lower bound: x\n" + head).agentsPartial, false);
});

test("budgetChip: the card warns when agent runs exceed the ceiling — the commands in the tooltip, card and panel alike", () => {
  const ag = (cmd, agent, runs) => ({ cmd: "/regent:" + cmd, agent, runs });
  const live = (agents, more) => Object.assign({ agents, agentsKnown: true, agentsPartial: false, runs: [{ cmd: "/regent:apply" }], total: { cost: 1, active: 60 }, live: true }, more);
  const files = { "proposal.md": PROPOSAL, "tasks.md": TASKS };  // Size: M — apply ceiling 3, cycle 11
  const over = live([ag("apply", "regent:backend-dev", 4)]);
  const full = build(files, {}, over), card = lib.cardModel(summaryOf(full), over);
  const c = lib.budgetChip(card);
  assert.deepEqual([c.text, c.cmds], ["over budget", ["/regent:apply"]]);
  assert.equal(c.title, "/regent:apply: 4 agent runs, ceiling 3 for size M — context/sdd.md → Subagent budget; the Usage tab has the table");
  assert.deepEqual(lib.budgetChip(full), c, "the panel model gives the same chip");
  // the whole cycle over too: both in the tooltip, the commands over their own ceiling in cmds
  const both = lib.budgetChip(lib.cardModel(summaryOf(full), live([ag("propose", "a", 3), ag("apply", "a", 3), ag("verify", "a", 4), ag("archive", "a", 2)])));
  assert.deepEqual(both.cmds, ["/regent:archive"]);
  assert.ok(both.title.startsWith("/regent:archive: 2 agent runs, ceiling 1 for size M; Whole cycle: 12 agent runs, ceiling 11 for size M"), both.title);
  // other commands have no ceiling and do not count to the cycle
  assert.equal(lib.budgetChip(lib.cardModel(summaryOf(full), live([ag("bugfix", "a", 20)]))), null);
  // within budget, no size, nothing counted: no chip
  assert.equal(lib.budgetChip(lib.cardModel(summaryOf(full), live([ag("apply", "a", 3)]))), null);
  assert.equal(lib.budgetChip(lib.cardModel(summaryOf(full, { size: "" }), over)), null);
  assert.equal(lib.budgetChip(lib.cardModel(summaryOf(full), live([], { agentsKnown: false }))), null);
  assert.equal(lib.budgetChip(lib.cardModel(summaryOf(full), null)), null);
  assert.ok(lib.budgetChip(lib.cardModel(summaryOf(full), live([ag("apply", "a", 4)], { agentsPartial: true }))).title.includes("(at least:"));
});

// ---------- full-text search ----------
test("searchChange: the file and line of every hit in the files of a change and in its health lines", () => {
  const files = [["proposal.md", "# Proposal\n\nLet users log in with a Password\n"], ["specs/auth.md", "### REQ-001: Login\r\n- AC-1: the password is checked\r\n"], ["tasks.md", "- [ ] T-01: hash the PASSWORD — files: src/auth.ts"]];
  const r = lib.searchChange(files, "WARN  ai/changes/x/tasks.md:1 T-01 without a password check\nINFO fine", "password", 10);
  assert.deepEqual(r.hits.map(h => [h.file, h.line]), [["proposal.md", 3], ["specs/auth.md", 2], ["tasks.md", 1], ["", 1]]);
  assert.equal(r.n, 4);
  assert.deepEqual([r.hits[0].pre, r.hits[0].hit, r.hits[0].post], ["Let users log in with a ", "Password", ""], "the text as written, the match apart");
  assert.deepEqual([r.hits[1].pre, r.hits[1].hit, r.hits[1].post], ["- AC-1: the ", "password", " is checked"], "no \\r in the text");
  assert.equal(r.hits[3].label, "Health");
  assert.equal(r.hits[0].label, "proposal.md:3");
});

test("searchChange: the preflight lines are searched after the health lines, labelled Preflight", () => {
  const r = lib.searchChange([["design.md", "the password"]], "WARN  x: no password", "password", 10, null, "ERROR ai/changes/x/specs/a.md:5 REQ-001 password collides");
  assert.deepEqual(r.hits.map(h => [h.file, h.line, h.label]), [["design.md", 1, "design.md:1"], ["", 1, "Health"], ["", 1, "Preflight"]]);
  assert.equal(lib.searchChange([], "", "password", 10, null, "").n, 0, "no preflight lines, no hit");
});

test("searchChange: the limit keeps the first hits and still counts all; a long line is cut around the match; markup stays text", () => {
  const body = Array.from({ length: 50 }, (_, i) => "line " + i + " needle").join("\n");
  const r = lib.searchChange([["design.md", body]], "", "needle", 3);
  assert.deepEqual([r.n, r.hits.length, r.hits[2].line], [50, 3, 3]);
  const long = "x".repeat(300) + " <b>needle</b> " + "y".repeat(300);
  const h = lib.searchChange([["design.md", long]], "", "needle", 3).hits[0];
  assert.ok(h.pre.length <= lib.SEARCH_PRE + 1 && h.post.length <= lib.SEARCH_POST + 1, "cut to the window");
  assert.ok(h.pre.startsWith("…") && h.post.endsWith("…"));
  assert.ok(h.pre.endsWith("<b>") && h.post.startsWith("</b>"), "raw text: the page escapes it");
  assert.equal(lib.searchChange([["a.md", "two needle needle"]], "", "needle", 9).n, 1, "one hit per line");
  assert.deepEqual(lib.searchChange([["a.md", "abc"]], "", "", 9), { n: 0, hits: [] });
  assert.deepEqual(lib.searchChange(undefined, undefined, "x", 9), { n: 0, hits: [] });
  assert.equal(lib.searchChange([["a.md", "Zażółć gęślą"]], "", "GĘŚLĄ".toLowerCase(), 9).n, 1, "case-insensitive beyond ASCII");
  assert.equal(lib.searchChange([["usage.md", "needle"], ["a.md", "needle"]], "", "needle", 9, (p) => p !== "usage.md").n, 1, "only the files the panel shows as tabs");
  assert.deepEqual(lib.searchChange([["a.md", "x\ncall f(a.b) [1]"]], "", "f(a.b) [1]", 9).hits.map(h => [h.line, h.hit]), [[2, "f(a.b) [1]"]], "the term is text, not a pattern");
  assert.equal(lib.searchChange([["a.md", "fxa_b"]], "", "f(a.b)", 9).n, 0);
});

test("searchTerm: content is searched from SEARCH_MIN characters on", () => {
  assert.equal(lib.SEARCH_MIN, 2);
  assert.equal(lib.searchTerm("  PassWord "), "password");
  assert.equal(lib.searchTerm("a"), "");
  assert.equal(lib.searchTerm(" a "), "");
  assert.equal(lib.searchTerm(undefined), "");
});

// ---------- insights (the Insights tab) ----------
// a summary of data.js "archive" as CHANGE_AWK writes it
const AR = (name, archived, o) => Object.assign({ name, dir: archived + "-" + name, archived, type: "feature", status: "Approved", ticket: "", created: "", size: "S", done: 1, total: 1,
  verdict: "PASS", vdate: "", summary: "", cost: "", active: "", regent: "", vruns: 0, vfail: [], cmdcost: [], why: "" }, o);
// well-formed: every tag closed in order, attribute values quoted, no stray < or &
function wellFormed(svg) {
  const stack = [], re = /<(\/?)([a-z]+)((?:\s+[a-zA-Z0-9-]+="[^"<]*")*)\s*(\/?)>|([<>])/g;
  let m, text = svg;
  while ((m = re.exec(svg))) {
    if (m[5]) return "stray " + m[5] + " at " + m.index;
    if (m[1]) { if (stack.pop() !== m[2]) return "unbalanced </" + m[2] + ">"; } else if (!m[4]) stack.push(m[2]);
  }
  if (/&(?!amp;|lt;|gt;|quot;|#39;)/.test(text)) return "raw &";
  return stack.length ? "unclosed " + stack.join(",") : "";
}

test("quant: median (mean of the two middles when even) and p90 by nearest rank; nothing without numbers", () => {
  assert.deepEqual(lib.quant([3, 1, 2]), { n: 3, median: 2, p90: 3 });
  assert.deepEqual(lib.quant([4, 1, 3, 2]), { n: 4, median: 2.5, p90: 4 });
  assert.deepEqual(lib.quant([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]), { n: 11, median: 6, p90: 10 });
  assert.deepEqual(lib.quant([null, NaN, "x"]), { n: 0, median: null, p90: null });
  assert.ok(lib.semverCmp("1.10.0", "1.9.2") > 0 && lib.semverCmp("1.4.0", "1.4.0") === 0 && lib.semverCmp("1.5.0", "unknown") < 0);
});

test("failedStages: [run, stage, name] of every failed stage — the vfail of the card equals the panel's", () => {
  const m = build({ "proposal.md": approved, "verification.md": VERIFICATION });
  assert.deepEqual(m.vfail, [[1, 2, "Spec Compliance"]]);
  assert.deepEqual(lib.cardModel({ place: "active", dir: "x", name: "x", vfail: [[1, 2, "Spec Compliance"]] }, null).vfail, m.vfail);
  assert.deepEqual(lib.cardModel({ place: "active", dir: "x", name: "x" }, null).vfail, []);
});

test("usageMap: runs and cost per command, in the order the commands first ran", () => {
  const u = lib.usageMap([R11("r1", "login", "/regent:propose", 100, 200), R11("r2", "login", "/regent:apply", 300, 400), R11("r3", "login", "/regent:propose", 500, 600),
    MB("r1", "main", 1), MB("r2", "main", 1), MB("r3", "main", 1)].join("\n")).login;
  assert.deepEqual(u.cmds.map(([c, n, x]) => [c, n, +x.toFixed(2)]), [["propose", 2, 0.02], ["apply", 1, 0.01]]);
});

test("insights: throughput per month by type, every month between, abandoned as its own series", () => {
  const I = lib.insights([AR("a", "2026-01-05"), AR("b", "2026-03-02", { type: "bugfix" }), AR("c", "2026-03-20", { status: "Abandoned" }), AR("d", "")], [], {});
  assert.deepEqual(I.throughput.months.map(r => [r.month, r.total]), [["2026-01", 1], ["2026-02", 0], ["2026-03", 2]]);
  assert.deepEqual(I.throughput.kinds, ["feature", "bugfix", "abandoned"]);
  assert.equal(I.throughput.undated, 1);
  assert.deepEqual(I.counts, { archived: 4, closed: 3, abandoned: 1, active: 0 });
});

test("insights: lead time by size and type; a change without Created is counted as missing", () => {
  const arch = [AR("a", "2026-01-11", { created: "2026-01-01" }), AR("b", "2026-01-21", { created: "2026-01-01" }), AR("c", "2026-02-01", { created: "2026-01-01", size: "M", type: "spike" }), AR("d", "2026-02-01")];
  const L = lib.insights(arch, [], {}).lead;
  assert.deepEqual([L.all.n, L.all.median, L.missing], [3, 20, 1]);
  assert.deepEqual(L.bySize.map(g => [g.key, g.n, g.median, g.p90]), [["S", 2, 15, 20], ["M", 1, 31, 31]]);
  assert.deepEqual(L.byType.map(g => g.key), ["feature", "other"]);
});

test("insights: cost per size from usage.md or the transcripts; an outlier over OUTLIER_X × the median of its size", () => {
  const arch = ["1.00", "1.20", "1.10", "9.00"].map((c, i) => AR("s" + i, "2026-01-0" + (i + 1), { cost: c, active: "600" })).concat(AR("live", "2026-01-09"), AR("none", "2026-01-09"));
  const live = { live: { total: { cost: 2, active: 60, regent: "1.5.0" }, cmds: [["apply", 1, 2]] } };
  const C = lib.insights(arch, [], live).cost;
  assert.deepEqual([C.measured, C.live, C.unmeasured], [5, 1, 1]);
  assert.deepEqual([C.bySize[0].n, C.bySize[0].cost.median, C.bySize[0].active.median], [5, 1.2, 600]);
  assert.deepEqual(C.outliers.map(o => [o.name, +o.x.toFixed(1)]), [["s3", 7.5]]);
  const few = lib.insights(arch.slice(0, 2).concat(AR("big", "2026-01-05", { cost: "50" })).slice(0, OUTLIER_N()), [], {}).cost;
  assert.deepEqual(few.outliers, [], "below OUTLIER_MIN changes of the size: no outlier");
});
function OUTLIER_N() { return lib.OUTLIER_MIN - 1; }

test("insights: by Regent version — a comparison only between versions with INSIGHT_MIN changes of the size", () => {
  const mk = (v, n, cost, size) => Array.from({ length: n }, (_, i) => AR(v + size + i, "2026-02-01", { cost: String(cost), active: "100", regent: v, size: size || "S", created: "2026-01-22" }));
  const arch = [].concat(mk("1.4.0", 5, 2), mk("1.10.0", 5, 1), mk("1.9.0", 4, 9), mk("1.4.0", 2, 3, "M"), mk("?", 1, 1), mk("1.4.0/1.5.0", 6, 1));
  const V = lib.insights(arch, [], {}).versions;
  assert.equal(V.min, lib.INSIGHT_MIN);
  assert.deepEqual(V.rows.map(r => [r.size, r.ver, r.n, r.cmp && [r.cmp.vs, r.cmp.cost, r.cmp.lead]]),
    [["S", "1.4.0", 5, null], ["S", "1.9.0", 4, null], ["S", "1.10.0", 5, ["1.4.0", -50, 0]], ["S", "1.4.0/1.5.0", 6, null], ["S", "unknown", 1, null], ["M", "1.4.0", 2, null]]);
  assert.equal(V.compared, true);
});

test("insights: verification — first-pass rate, average runs to PASS, the stage that fails most; active changes count", () => {
  const arch = [AR("a", "2026-01-01", { vruns: 1 }), AR("b", "2026-01-02", { vruns: 2, vfail: [[1, 3, "Code Review"]], cost: "1", cmdcost: [["verify", 3, 1]] }),
    AR("c", "2026-01-03", { vruns: 3, vfail: [[1, 3, "Code Review"], [2, 3, "Code Review"], [2, 8, "Smoke"]], verdict: "FAIL" }), AR("x", "2026-01-04", { status: "Abandoned", vruns: 1, vfail: [[1, 1, "Tests"]] })];
  const act = [lib.cardModel({ place: "active", dir: "d", name: "d", vruns: 1, verdict: "PASS", vfail: [[1, 8, "Smoke"]] }, null)];
  const Q = lib.insights(arch, act, {}).verify;
  assert.deepEqual([Q.n, Q.firstPass, Q.passed, Q.runsToPass], [4, 1, 3, 4 / 3]);
  assert.deepEqual(Q.stages.map(s => [s.n, s.name, s.changes, s.fails]), [[3, "Code Review", 2, 3], [8, "Smoke", 2, 2]]);
  assert.deepEqual(Q.verifyCmd, { n: 1, mean: 3 });
});

test("insights: abandoned — share of the archive and the reason; cost by command over cycle commands and other", () => {
  const arch = [AR("a", "2026-01-01", { cost: "3", cmdcost: [["propose", 1, 1], ["apply", 2, 1.5], ["dashboard", 1, 0.5]] }),
    AR("x", "2026-01-04", { status: "Abandoned", why: "vendor dropped the API", done: 1, total: 4 })];
  const act = [Object.assign(lib.cardModel({ place: "active", dir: "d", name: "d" }, { cmds: [["verify", 1, 1]], total: { cost: 1 } }))];
  const I = lib.insights(arch, act, {});
  assert.deepEqual([I.abandoned.n, I.abandoned.share, I.abandoned.list[0].why, I.abandoned.list[0].total], [1, 0.5, "vendor dropped the API", 4]);
  assert.deepEqual(I.commands.parts.map(p => [p.cmd, p.runs, p.cost, p.share]), [["propose", 1, 1, 0.25], ["apply", 2, 1.5, 0.375], ["verify", 1, 1, 0.25], ["other", 1, 0.5, 0.125]]);
  assert.deepEqual([I.commands.total, I.commands.changes, I.commands.other], [4, 2, ["dashboard"]]);
  const empty = lib.insights([], [], {});
  assert.deepEqual([empty.throughput.months, empty.verify.rate, empty.abandoned.share, empty.commands.parts], [[], null, null, []]);
});

test("insights SVG: well-formed, escaped, geometry inside the view box", () => {
  const months = [{ month: "2025-12", counts: { feature: 2, abandoned: 1 }, total: 3 }, { month: "2026-01", counts: {}, total: 0 }, { month: "2026-02", counts: { bugfix: 1 }, total: 1 }];
  const s = lib.svgStack(months, ["feature", "bugfix", "abandoned"]);
  assert.equal(wellFormed(s), "");
  assert.match(s, /<title>Dec 2025: feature 2<\/title>/);
  assert.equal((s.match(/<rect /g) || []).length, 3);
  assert.ok(/>2026</.test(s) && />2025</.test(s), "the year under the first column and under January");
  for (const y of s.matchAll(/ y="(-?[\d.]+)" width="\d+" height="([\d.]+)"/g)) assert.ok(+y[1] >= 0 && +y[1] + +y[2] <= 124, "inside the plot");
  const r = lib.svgRangeBar(5, 20, 10, 'a "b" <c>');
  assert.equal(wellFormed(r), "");
  assert.match(r, /class="p90" x="0" y="3" width="100.0"/, "clamped to the scale");
  assert.match(r, /aria-label="a &quot;b&quot; &lt;c&gt;"/);
  assert.equal(wellFormed(lib.svgRangeBar(null, null, 0)), "");
  const sh = lib.svgShare([{ cmd: "propose", share: 0.25 }, { cmd: "apply", share: 0.75 }, { cmd: "other", share: 0 }]);
  assert.equal(wellFormed(sh), "");
  assert.deepEqual([...sh.matchAll(/x="([\d.]+)" y="0" width="([\d.]+)"/g)].map(m => [+m[1], +m[2]]), [[0, 24.4], [25, 75]]);
});

// ---------- specs ----------
test("specIndex: the index of data.js per domain, its requirements in order; specDomains adds a spec with none", () => {
  const idx = "auth: REQ-001 Login (AC: 2)\nauth: REQ-005 Logout: the (AC) end (AC: 1)\npay: REQ-002  (AC: 0)\nnoise line\n";
  const d = lib.specIndex(idx);
  assert.deepEqual(d.map(x => [x.dom, x.req, x.ac]), [["auth", 2, 3], ["pay", 1, 0]]);
  assert.deepEqual(d[0].reqs, [{ id: "REQ-001", title: "Login", ac: 2 }, { id: "REQ-005", title: "Logout: the (AC) end", ac: 1 }]);
  assert.equal(d[1].reqs[0].title, "");
  assert.deepEqual(lib.specIndex(""), []);
  assert.deepEqual(lib.specDomains(idx, { pay: "1", zeta: "2", auth: "3" }).map(x => [x.dom, x.req]), [["auth", 2], ["pay", 1], ["zeta", 0]]);
  assert.deepEqual(lib.specDomains("", undefined), []);
});

test("reqChanges: per REQ the changes that touched it — active first, then archived newest first, kinds in a fixed order", () => {
  const by = lib.reqChanges(
    [{ name: "sso", dir: "sso", reqs: { "REQ-001": "tm" } }],
    [{ name: "old", dir: "2026-01-01-old", archived: "2026-01-01", reqs: { "REQ-001": "at" } },
     { name: "new", dir: "2026-03-01-new", archived: "2026-03-01", reqs: { "REQ-001": "r", "REQ-009": "t" } },
     { name: "none", dir: "2026-02-01-none", archived: "2026-02-01" }]);
  assert.deepEqual(by["REQ-001"].map(c => [c.name, c.key, c.place, c.kinds.join(",")]), [
    ["sso", "active/sso", "active", "modified,tasks"], ["new", "archive/2026-03-01-new", "archive", "removed"], ["old", "archive/2026-01-01-old", "archive", "added,tasks"]]);
  assert.deepEqual(Object.keys(by).sort(), ["REQ-001", "REQ-009"]);
  assert.deepEqual(lib.reqKinds(""), []);
  assert.deepEqual(lib.reqChanges(null, undefined), {});
});

test("reqs with domains: letters before the colon, the delta domains after it; a board without them still reads", () => {
  assert.deepEqual(lib.reqKinds("at:auth"), ["added", "tasks"], "the a of auth is no letter");
  assert.deepEqual(lib.reqKinds("t"), ["tasks"]);
  assert.deepEqual(lib.reqDomains("m:auth,billing"), ["auth", "billing"]);
  assert.deepEqual(lib.reqDomains("tm"), []);
  const by = lib.reqChanges([{ name: "sso", dir: "sso", reqs: { "REQ-001": "tm:auth" } }], []);
  assert.deepEqual(by["REQ-001"][0].kinds, ["modified", "tasks"]);
});

test("reqsOf: the reqs field from the files of a change — tasks, deltas per domain, fences and comments skipped", () => {
  const files = [
    ["tasks.md", "- [x] T-01: REQ-001 and REQ-004\r\n```\n- [ ] T-09: REQ-099\n```\nREQ-098 outside a task"],
    ["specs/auth.md", "## ADDED\n<!-- ### REQ-097: hidden\n-->\n### REQ-004: new\n## MODIFIED\n### REQ-001: changed\n```\n### REQ-096: code\n```"],
    ["specs/billing.md", "## ADDED\n### REQ-004: also here\n## REMOVED\n### REQ-005: gone"],
  ];
  assert.deepEqual(lib.reqsOf(files), { "REQ-001": "tm:auth", "REQ-004": "ta:auth,billing", "REQ-005": "r:billing" });
  assert.deepEqual(lib.reqsOf([]), {});
});

test("pendingReqs: what active changes ADD that the main spec of the delta's domain does not hold yet", () => {
  const index = "auth: REQ-001 Login (AC: 2)\nauth: REQ-002 Logout (AC: 1)";
  const p = lib.pendingReqs([
    { name: "sso", dir: "sso", reqs: { "REQ-010": "a:auth", "REQ-001": "m:auth", "REQ-002": "a:auth" } },
    { name: "pay", dir: "pay", reqs: { "REQ-010": "at:auth", "REQ-003": "a:billing", "REQ-009": "a:auth" } },
    { name: "old", dir: "old", reqs: { "REQ-011": "a" } },
  ], index);
  assert.deepEqual(p, {
    auth: [{ id: "REQ-009", changes: [{ name: "pay", key: "active/pay" }] },
      { id: "REQ-010", changes: [{ name: "sso", key: "active/sso" }, { name: "pay", key: "active/pay" }] }],
    billing: [{ id: "REQ-003", changes: [{ name: "pay", key: "active/pay" }] }],
  }, "REQ-002 is in the spec (a collision preflight reports), REQ-011 has no domain");
  assert.deepEqual(lib.pendingReqs(null, ""), {});
});

test("deltaReqs: title, AC count and block of the requirements a change's delta holds for a domain — by the parser of the main specs", () => {
  const delta = ["# Spec: logging — Delta for sherpa", "<!-- ### REQ-090: commented out -->", "", "## ADDED", "",
    "### REQ-001: Log every request", "", "**Given** a request", "", "**Acceptance Criteria:**", "- AC-1: one line per request", "- AC-2: the status is logged", "", "---", "",
    "### REQ-002: Redact secrets", "- AC-1: tokens are masked", "", "## MODIFIED", "", "### REQ-005: Level from the environment", "- AC-1: LOG_LEVEL wins (unchanged)"].join("\n");
  const files = [["tasks.md", "- [ ] 1.1 REQ-001"], ["specs/logging.md", delta], ["specs/auth.md", "## ADDED\n### REQ-001: Other domain\n- AC-1: x"]];
  const d = lib.deltaReqs(files, "logging");
  assert.deepEqual(Object.keys(d), ["REQ-001", "REQ-002", "REQ-005"]);
  assert.deepEqual([d["REQ-001"].title, d["REQ-001"].ac, d["REQ-002"].title, d["REQ-002"].ac], ["Log every request", 2, "Redact secrets", 1]);
  assert.match(d["REQ-001"].body, /^\*\*Given\*\* a request/);
  assert.equal(lib.deltaReqs(files, "auth")["REQ-001"].title, "Other domain");
  assert.deepEqual(lib.deltaReqs(files, "billing"), {}, "no delta for the domain");
  assert.deepEqual(lib.deltaReqs(null, "logging"), {});
});

test("parseSpec: the line of each requirement heading in the spec file — after a comment that spans lines too", () => {
  const s = lib.parseSpec("# Spec\n<!-- a\nb -->\n### REQ-001: One\n- AC-1: x\n\n### REQ-002: Two\n");
  assert.deepEqual(s.reqs.map(r => [r.id, r.line]), [["REQ-001", 4], ["REQ-002", 7]]);
});

test("historyFinding: the retrospective finding of a History row, NO FINDINGS is none, the ABANDONED mark", () => {
  assert.deepEqual(lib.historyFinding("Login added. Retro: tests ran late — run them first."), { text: "Login added.", finding: "tests ran late — run them first.", abandoned: false });
  assert.deepEqual(lib.historyFinding("Login added + FINDING: missing pattern"), { text: "Login added", finding: "missing pattern", abandoned: false });
  assert.deepEqual(lib.historyFinding("Login added (retrospective: none worth a revise)"), { text: "Login added", finding: "none worth a revise", abandoned: false });
  assert.deepEqual(lib.historyFinding("Login added. Retro: NO FINDINGS"), { text: "Login added.", finding: "", abandoned: false });
  assert.deepEqual(lib.historyFinding("ABANDONED: vendor dropped the API"), { text: "ABANDONED: vendor dropped the API", finding: "", abandoned: true });
  assert.deepEqual(lib.historyFinding("Retroactive fix of the retro-board"), { text: "Retroactive fix of the retro-board", finding: "", abandoned: false });
  assert.deepEqual(lib.historyFinding(undefined), { text: "", finding: "", abandoned: false });
});

test("parseSpec: requirements with their block and AC, the History table — comments, code blocks and other sections skipped", () => {
  const src = [
    "# Spec: auth", "", "<!-- ### REQ-090: commented out -->", "", "## Requirements", "",
    "### REQ-001: Login", "", "**Given** a user", "**Then** in", "", "**Acceptance Criteria:**", "- AC-1: correct password logs in", "- **AC-2:** wrong one fails", "",
    "```", "### REQ-091: inside a code block", "- AC-9: not one", "```", "", "---", "",
    "### REQ-005 Logout", "- AC-1: the session ends", "", "---", "",
    "### Not a requirement", "- AC-7: outside", "",
    "## History", "", "| Date | Change | Type | Description |", "|------|--------|------|-------------|",
    "| 2026-01-02 | `old-change` | bugfix | Fix the loop. Retro: write the test first |",
    "| 2026-02-03 | next | feature | ABANDONED: vendor \\| API gone |", "",
    "## Notes", "| not | history |",
  ].join("\r\n");
  const s = lib.parseSpec(src);
  assert.deepEqual(s.reqs.map(r => [r.id, r.title, r.acs.map(a => a.id + "=" + a.text)]), [
    ["REQ-001", "Login", ["AC-1=correct password logs in", "AC-2=wrong one fails"]], ["REQ-005", "Logout", ["AC-1=the session ends"]]]);
  assert.ok(s.reqs[0].body.startsWith("**Given** a user") && s.reqs[0].body.includes("### REQ-091") && !/---\s*$/.test(s.reqs[0].body));
  assert.equal(s.reqs[1].body, "- AC-1: the session ends");
  assert.deepEqual(s.history, [
    { date: "2026-01-02", change: "old-change", type: "bugfix", text: "Fix the loop.", finding: "write the test first", abandoned: false },
    { date: "2026-02-03", change: "next", type: "feature", text: "ABANDONED: vendor | API gone", finding: "", abandoned: true }]);
  assert.deepEqual(lib.parseSpec(""), { reqs: [], history: [] });
  // a History table without a header row: the template's column order
  assert.equal(lib.parseSpec("## History\n| 2026-01-01 | x | feature | y |").history[0].change, "x");
});

// ---------- changes on other branches ----------
test("ghostCards: changes of other branches not in this working tree, one card per change — the branch furthest on", () => {
  const g = lib.ghostCards([
    ["feat/a", "sso", "Approved", 1, 4, ""], ["feat/b", "sso", "Approved", 3, 4, "/w/b"], ["feat/c", "sso", "Draft", 0, 0, ""],
    ["feat/a", "here", "Draft", 0, 0, ""], ["feat/a", "old", "Approved", 2, 2, ""], ["feat/a", "2026-01-01-gone", "", 0, 0, ""],
    ["(detached)", "lone", "", "0", "0", "/w/d"], ["x", "", "", 0, 0, ""]],
    [{ dir: "here" }], [{ name: "old", dir: "2026-01-02-old" }, { name: "gone", dir: "2026-01-01-gone" }]);
  assert.deepEqual(g.map(x => [x.name, x.branch, x.status, x.done, x.total, x.worktree, x.others.join(",")]), [
    ["lone", "(detached)", "", 0, 0, "/w/d", ""], ["sso", "feat/b", "Approved", 3, 4, "/w/b", "feat/a,feat/c"]]);
  assert.deepEqual(lib.ghostCards(undefined, null, undefined), []);
});

// ---------- the home page across projects ----------
test("projectSummary: a project from its data.js — the board's columns, its Your move rows ranked, tasks, cost", () => {
  const S = (name, o) => Object.assign({ name, dir: name, place: "active", status: "Approved", proposal: 1, verification: 0, done: 0, total: 0, drift: 0 }, o);
  const d = {
    project: "shop", branch: "main", generated: "2026-11-17 10:00:00", sigs: { b: "9" },
    changes: [
      S("b", { status: "Draft" }), S("a", { status: "Draft" }), S("ready"), S("doing", { done: 1, total: 3 }),
      S("done", { done: 2, total: 2 }), S("bad", { done: 1, total: 1, verification: 1, verdict: "FAIL" }),
      S("ok", { done: 1, total: 1, verification: 1, verdict: "PASS" }), S("moved", { done: 1, total: 1, verification: 1, verdict: "PASS", drift: 2 }),
    ],
    archive: [AR("old", "2026-01-01", { cost: "2.50" }), AR("measured", "2026-01-02"), AR("nothing", "2026-01-03")],
    usage: [RB("r1", "doing", "/regent:apply", 100), MB("r1", "main", 1), RB("r2", "measured", "/regent:apply", 50), MB("r2", "main", 1)].join("\n"),
  };
  const s = lib.projectSummary(d);
  assert.deepEqual([s.project, s.branch, s.generated, s.active, s.archived, s.done, s.total], ["shop", "main", "2026-11-17 10:00:00", 8, 3, 6, 8]);
  assert.deepEqual(s.cols, { propose: 2, ready: 1, apply: 1, verify: 2, close: 2 });
  assert.deepEqual(s.moves.map(m => [m.name, m.kind, m.what, m.next]), [
    ["bad", "bad", "Verification failed", "/regent:verify bad"],
    ["a", "you", "Review the proposal", "/regent:propose a"], ["b", "you", "Review the proposal", "/regent:propose b"],
    ["done", "you", "Run verification", "/regent:verify done"],
    ["moved", "warn", "Code changed after verification", "/regent:archive moved"]]);
  assert.equal(s.moves[1].key, "active/a", "a row opens the change on its board");
  assert.deepEqual([s.cost.active, +s.cost.all.toFixed(4)], [0.01, 2.52], "active: what the hooks measured; all: + usage.md or the measurement of the archive");
  assert.equal(d.changes[0].sig, undefined, "the summaries of data.js are not changed");
  const e = lib.projectSummary({});
  assert.deepEqual([e.active, e.archived, e.moves, e.cost, e.cols.propose], [0, 0, [], { active: 0, all: 0 }, 0]);
});

// ---------- links to the editor and to tickets ----------
test("editorLink: a file of the project in the editor of REGENT_BOARD_EDITOR — none without a root (a snapshot)", () => {
  const rel = "ai/changes/login/tasks.md";
  assert.deepEqual(lib.editorLink("vscode", "/home/me/shop", rel), { href: "vscode://file/home/me/shop/ai/changes/login/tasks.md", label: "VS Code" });
  assert.equal(lib.editorLink("cursor", "/home/me/shop/", rel, 12).href, "cursor://file/home/me/shop/ai/changes/login/tasks.md:12");
  assert.equal(lib.editorLink("vscode", "C:/work/my shop", "ai/changes/a#1/x.md").href, "vscode://file/C:/work/my%20shop/ai/changes/a%231/x.md", "a Windows drive kept, the rest encoded");
  assert.deepEqual(lib.editorLink("phpstorm", "/w/p", rel, 3), { href: "phpstorm://open?file=%2Fw%2Fp%2Fai%2Fchanges%2Flogin%2Ftasks.md&line=3", label: "PhpStorm" });
  assert.equal(lib.editorLink("idea", "/w/p", "a.md").href, "idea://open?file=%2Fw%2Fp%2Fa.md");
  assert.equal(lib.editorLink("webstorm", "/w/p", "a.md").label, "WebStorm");
  for (const [ed, root, r] of [["none", "/w", rel], ["vscode", "", rel], ["vscode", "/w", ""], ["emacs", "/w", rel], ["toString", "/w", rel], [undefined, "/w", rel]]) {
    assert.equal(lib.editorLink(ed, root, r), null, `${ed} ${root} ${r}`);
  }
});

test("ticketHref: the address of a ticket from the pattern — only an http(s) pattern with {id}, only a key", () => {
  assert.equal(lib.ticketHref("https://jira.example.com/browse/{id}", "CAP-2812"), "https://jira.example.com/browse/CAP-2812");
  assert.equal(lib.ticketHref("http://t.example/{id}?from={id}", "GH#12"), "http://t.example/GH%2312?from=GH%2312");
  for (const [p, id] of [["", "CAP-1"], ["https://x/{id}", ""], ["https://x/browse", "CAP-1"], ["javascript:alert({id})", "CAP-1"],
    ["https://x/{id}", "javascript:alert(1)"], ["https://x/{id}", "a b"], ["https://x/{id}", "../admin"], [undefined, "CAP-1"]]) {
    assert.equal(lib.ticketHref(p, id), "", `${p} ${id}`);
  }
});

test("commitHref: the address of a task commit — an http(s) pattern with {sha} and no credentials, a hex hash", () => {
  const sha = "0fb7c035b10ec8502a46f9ba9dbff33ceedd0e9c";
  assert.equal(lib.commitHref("https://gitlab.example.com/g/r/-/commit/{sha}", sha), "https://gitlab.example.com/g/r/-/commit/" + sha);
  assert.equal(lib.commitHref("https://github.com/o/r/commit/{sha}", "ABC1234"), "https://github.com/o/r/commit/abc1234");
  assert.equal(lib.commitHref("http://h:8080/g/r/-/commit/{sha}", "abc1234"), "http://h:8080/g/r/-/commit/abc1234");
  for (const [p, h] of [["", sha], [undefined, sha], ["https://x/c/{sha}", ""], ["https://x/c/", sha], ["javascript:alert({sha})", sha],
    ["https://u:p@x/c/{sha}", sha], ["https://x@y/c/{sha}", sha], ["https://x/c/{sha}", "abc12"], ["https://x/c/{sha}", "xyz1234"],
    ["https://x/c/{sha}", sha + "0"], ["https://x/c/{sha}", "abc1234/../x"]]) {
    assert.equal(lib.commitHref(p, h), "", `${p} ${h}`);
  }
  // the commit map keeps the full hash git dated, for the link
  assert.equal(lib.commitMap(sha + "\t2026-11-01\tfeat: x").get("0fb7c03").full, sha);
});

test("parseRuns: with several runs Run 1 is derived from its stage table, not the top header", () => {
  const tbl = (st) => "| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | " + st + " |\n";
  const re = "\n## Re-verify 2 — 2026-11-18\nVerdict: PASS\n" + tbl("✅");
  let r = lib.parseRuns("Verdict: PASS\nDate: 2026-11-19\n" + tbl("🔴 broken") + re);
  assert.deepEqual([r[0].verdict, r[0].date, r[1].verdict, r[1].date], ["FAIL", "", "PASS", "2026-11-18"]);
  r = lib.parseRuns("Verdict: PASS\nDate: 2026-11-19\n" + tbl("✅ ok") + re);
  assert.deepEqual([r[0].verdict, r[0].date], ["PASS", ""]);
  r = lib.parseRuns("Verdict: PASS\nDate: 2026-11-19\n" + tbl("🟡 note") + re);
  assert.equal(r[0].verdict, "PASS", "a warning does not block");
  r = lib.parseRuns("Verdict: FAIL\nDate: 2026-11-19\n" + tbl("❌ x"));
  assert.deepEqual([r[0].verdict, r[0].date, !!r[0].derived], ["FAIL", "2026-11-19", false], "a single run keeps the header");
});

test("parseRuns: a Run 1 section keeps its own verdict and date next to later rounds", () => {
  const tbl = (st) => "| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | " + st + " |\n";
  const top = "# Verification: x\n\nVerdict: PASS\nDate: 2026-11-19\nCommit HEAD: bbb\n\n";
  const run1 = "## Run 1 — 2026-11-10\n\nVerdict: FAIL\nCommit HEAD: aaa\n\n" + tbl("🔴 broken") + "\n### Issues\n- [Stage 1] 🔴 x\n";
  const re = "\n## Re-verify 2 — 2026-11-19\n\nVerdict: PASS\nCommit HEAD: bbb\n\n" + tbl("✅");
  let r = lib.parseRuns(top + run1 + re);
  assert.equal(r.length, 2, "the top header and the Run 1 heading are no runs of their own");
  assert.deepEqual(r.map(x => [x.title, x.verdict, x.date, !!x.derived]), [["", "FAIL", "2026-11-10", false], ["", "PASS", "2026-11-19", false]]);
  // the stage table says PASS but Run 1 recorded FAIL: its own verdict wins over the derived one
  r = lib.parseRuns(top + run1.replace("🔴 broken", "✅").replace("Verdict: FAIL", "Verdict: WARN") + re);
  assert.deepEqual([r[0].verdict, r[0].date, !!r[0].derived], ["WARN", "2026-11-10", false]);
  // a single run in the new format: Run 1 section, not the header
  r = lib.parseRuns(top.replace("PASS", "FAIL").replace("2026-11-19", "2026-11-12") + run1.replace("FAIL", "PASS").replace("🔴 broken", "✅"));
  assert.deepEqual(r.map(x => [x.verdict, x.date, !!x.derived]), [["PASS", "2026-11-10", false]]);
  // a note after the date stays the title; "Run 2" is stripped like "Re-verify 2" but is not Run 1's own section
  r = lib.parseRuns(top + "## Run 1 — 2026-11-10 — first pass\nVerdict: FAIL\n" + tbl("❌ x") + "\n## Run 2 — 2026-11-11\nVerdict: PASS\n" + tbl("✅"));
  assert.deepEqual(r.map(x => [x.title, x.verdict, x.date, !!x.derived]), [["first pass", "FAIL", "2026-11-10", false], ["", "PASS", "2026-11-11", false]]);
  // an old file (round 1 straight under the header) is still derived
  r = lib.parseRuns("# Verification: x\n\nVerdict: PASS\nDate: 2026-11-19\n\n" + tbl("🔴 broken") + re);
  assert.deepEqual([r[0].verdict, r[0].date, !!r[0].derived, r[1].verdict, r[1].date], ["FAIL", "", true, "PASS", "2026-11-19"]);
  // the pre-header block alone (no table) gives no run
  assert.deepEqual(lib.parseRuns(top), []);
});

test("parseRuns: a Re-verify heading gives its date to the run and no title", () => {
  const tbl = "\n| # | Stage | Status |\n|---|---|---|\n| 1 | Tests | PASS |\n";
  const run = (h, extra = "") => lib.parseRuns("## " + h + "\n" + extra + tbl)[0];
  let r = run("Re-verify 2 — 2026-11-18", "Verdict: FAIL\n");
  assert.deepEqual([r.title, r.date, r.verdict], ["", "2026-11-18", "FAIL"]);
  assert.deepEqual([run("re-verify 3 - 2026-11-19").title, run("re-verify 3 - 2026-11-19").date], ["", "2026-11-19"]);
  assert.equal(run("Ponowna weryfikacja 2: 2026-11-18").date, "2026-11-18");
  r = run("Re-verify 2 — 2026-11-18", "Date: 2026-11-20\n");
  assert.equal(r.date, "2026-11-20", "a Date line wins over the heading date");
  r = run("Re-verify 4 — 2026-11-19 — after the hotfix");
  assert.deepEqual([r.title, r.date], ["after the hotfix", "2026-11-19"]);
  r = run("2026-11-19");
  assert.deepEqual([r.title, r.date], ["", "2026-11-19"]);
  r = run("Re-verify 2");
  assert.deepEqual([r.title, r.date], ["", ""]);
  r = run("Re-verify after round 1");
  assert.deepEqual([r.title, r.date], ["Re-verify after round 1", ""], "other headings stay");
  r = run("Run 1 — 2026-11-10");
  assert.deepEqual([r.title, r.date, r.own], ["", "2026-11-10", true], "Run 1 is stripped like Re-verify");
  r = run("Run 3");
  assert.deepEqual([r.title, r.date, !!r.own], ["", "", false]);
  r = lib.parseRuns("# Verification: X\nVerdict: PASS\nDate: 2026-10-20\n" + tbl)[0];
  assert.deepEqual([r.title, r.date], ["", "2026-10-20"], "the first run is unaffected");
});

// ---------- autopilot (data.js "autopilot", scripts/dashboard.sh autopilot_part) ----------
// 2026-11-23 12:00 UTC; the next window 22:00-07:00
const AP_NOW = 1795435200, AP_W = [AP_NOW + 36000, AP_NOW + 68400];
function apData(over) {
  return Object.assign({
    ok: true, error: "", enabled: true, autonomy: "spec", mode: "live", window: "22:00-07:00", days: "mon,tue,wed,thu,fri,sat,sun",
    outside: "off", phase: "off", wnext: AP_W, stop: null, lock: null,
    budget: { h5: 3.25, d7: 13.25, b5: 15, b7: 150, left: 11.75, reason: "ok", until: 0 },
    snap: { at: AP_NOW - 300, h5: 42.5, h5r: AP_NOW + 5400, h5stop: 85, d7: 12, d7r: AP_NOW + 345600, d7stop: 80 },
    wt: ["12-fix-login"],
    ticks: [["2026-11-23T11:10:00", "TICK 12 phase=window picked=- step=- outcome=- spent=0.00 remaining=0.00 foreign=0 <img src=x onerror=alert(1)>"],
      ["2026-11-23T11:20:00", "PICK 12 apply est=1.50 remaining=13.50 size=S"],
      ["2026-11-23T11:21:00", "TICK 0 phase=window picked=PROJ-7 step=apply outcome=advanced spent=1.25 remaining=12.00 foreign=0"]],
    shadow: null,
  }, over || {});
}

test("autopilotState: the gate's order — config, kill switch, enabled, the window, the limits; then shadow or working", () => {
  const st = (over, now = AP_NOW) => lib.autopilotState(apData(over), now, 0);
  assert.deepEqual(st({ ok: false, error: "ERROR ai/autopilot.conf:3 mode: 'x' is not one of live | shadow" }),
    { kind: "stop", label: "Stopped", detail: "ai/autopilot.conf has an error: ai/autopilot.conf:3 mode: 'x' is not one of live | shadow" });
  assert.equal(st({ stop: "stopped 2026-11-23 11:30 by /regent stop on issue 12 (alice)" }).detail,
    "stopped 2026-11-23 11:30 by /regent stop on issue 12 (alice) · autopilot.sh resume removes it");
  assert.equal(st({ stop: "" }).detail, "the kill switch is set · autopilot.sh resume removes it", "an empty STOP file still stops");
  assert.deepEqual(st({ enabled: false }), { kind: "stop", label: "Stopped", detail: "enabled = false in ai/autopilot.conf" });
  // another SDD directory: data.js names the config's path (ap.conf)
  assert.equal(st({ enabled: false, conf: "sdd/autopilot.conf" }).detail, "enabled = false in sdd/autopilot.conf");
  assert.equal(st({ ok: false, error: "ERROR sdd/autopilot.conf:3 x", conf: "sdd/autopilot.conf" }).detail,
    "sdd/autopilot.conf has an error: sdd/autopilot.conf:3 x");
  assert.deepEqual(st({}), { kind: "wait", label: "Waiting for the window", detail: "opens at 22:00" });
  // a limit that outlasts the start of the window is named with it
  const lim = { h5: 15, d7: 20, b5: 15, b7: 150, left: 0, reason: "budget-5h", until: AP_W[0] + 1800 };
  assert.equal(st({ budget: lim }).detail, "opens at 22:00; then limits until 22:30: the 5-hour budget is spent");
  // inside the window (the strip turns over without a rebuild)
  const inWin = AP_W[0] + 60;
  assert.deepEqual(st({ budget: lim }, inWin), { kind: "limits", label: "Limits until 22:30", detail: "the 5-hour budget is spent" });
  assert.deepEqual(st({ budget: Object.assign({}, lim, { reason: "limit-hit", until: 0 }) }, inWin), { kind: "limits", label: "Limits", detail: "a step hit the usage limit" });
  assert.equal(st({ budget: Object.assign({}, lim, { until: inWin - 1 }) }, inWin).kind, "work", "a limit that ended no longer blocks");
  assert.deepEqual(st({}, inWin), { kind: "work", label: "Working", detail: "one step per tick while the window is open" });
  assert.deepEqual(st({ lock: ["host-a", inWin - 120] }, inWin), { kind: "work", label: "Working", detail: "a tick is running since 21:59 on host-a" });
  assert.equal(st({ mode: "shadow" }, inWin).kind, "shadow");
  assert.equal(st({ mode: "shadow" }).kind, "wait", "shadow mode waits for the window like a live one");
  // schedule.outside = reduced: outside the window it works
  assert.equal(st({ outside: "reduced" }).kind, "work");
  // a window that passed without a rebuild: waiting, the start from the config
  assert.deepEqual(st({}, AP_W[1] + 60), { kind: "wait", label: "Waiting for the window", detail: "opens at 22:00" });
  // a limit on another day names its date
  assert.equal(st({ budget: Object.assign({}, lim, { until: AP_NOW + 2 * 86400 }) }, inWin).label, "Limits until 2026-11-25 12:00");
});

test("autopilotPhase and autopilotWhen: the window from the build's bounds, a time of today without its date", () => {
  assert.equal(lib.autopilotPhase(apData(), AP_NOW), "off");
  assert.equal(lib.autopilotPhase(apData(), AP_W[0]), "window");
  assert.equal(lib.autopilotPhase(apData(), AP_W[1]), "off", "the end is outside");
  assert.equal(lib.autopilotPhase(apData({ outside: "reduced" }), AP_NOW), "outside");
  assert.equal(lib.autopilotPhase(apData({ wnext: [0, 0] }), AP_NOW), "off", "no window known");
  assert.equal(lib.autopilotWhen(AP_NOW + 600, AP_NOW, 0), "12:10");
  assert.equal(lib.autopilotWhen(AP_NOW + 86400, AP_NOW, 0), "2026-11-24 12:00");
  assert.equal(lib.autopilotWhen(AP_NOW + 600, AP_NOW, 120), "14:10", "the zone given");
  assert.equal(lib.autopilotWhen(0, AP_NOW, 0), "");
});

test("autopilotTick and autopilotLast: the fields of a TICK line and its summary in words", () => {
  const t = lib.autopilotTick("TICK 0 phase=window picked=12 step=apply outcome=advanced spent=1.25 remaining=12.00 foreign=0");
  assert.deepEqual([t.exit, t.phase, t.picked, t.step, t.outcome, t.spent, t.foreign], [0, "window", "12", "apply", "advanced", "1.25", "0"]);
  assert.equal(t.text, "12 apply: advanced, spent $1.25");
  const txt = (l) => lib.autopilotTick(l).text;
  assert.equal(txt("TICK 10 phase=off picked=- step=- outcome=- spent=0.00 remaining=15.00 foreign=0"), "nothing to do");
  assert.equal(txt("TICK 12 phase=window picked=- step=- outcome=- spent=0.00"), "blocked by limits");
  assert.equal(txt("TICK 11 phase=- picked=- step=- outcome=- spent=0.00"), "stopped at the gate");
  assert.equal(txt("TICK 3 phase=window picked=9 step=verify outcome=needs-human spent=2.40"), "9 verify: needs-human, spent $2.40");
  assert.equal(txt("TICK 2 phase=- picked=- step=- outcome=-"), "error (exit 2)");
  assert.equal(txt("TICK 7"), "exit 7");
  assert.equal(lib.autopilotTick("PICK 12 apply est=1.50"), null);
  assert.equal(lib.autopilotTick(""), null);
  const last = lib.autopilotLast(apData());
  assert.deepEqual([last.at, last.tick.picked], ["2026-11-23T11:21:00", "PROJ-7"]);
  assert.equal(lib.autopilotLast(apData({ ticks: [["2026-11-23T11:20:00", "PICK 12 apply"]] })), null);
});

test("autopilotMeter: the bar's share and its kind — ok, warn from 80 %, bad when spent", () => {
  assert.deepEqual(lib.autopilotMeter(3.25, 15), { pct: 22, kind: "ok" });
  assert.deepEqual(lib.autopilotMeter(12, 15), { pct: 80, kind: "warn" });
  assert.deepEqual(lib.autopilotMeter(15, 15), { pct: 100, kind: "bad" });
  assert.deepEqual(lib.autopilotMeter(20, 15), { pct: 100, kind: "bad" }, "never past the track");
  assert.deepEqual(lib.autopilotMeter(0, 0), { pct: 0, kind: "ok" });
  assert.deepEqual(lib.autopilotMeter(1, 0), { pct: 100, kind: "bad" }, "a zero budget with spend");
});

test("autopilotOn: a change of autopilot — its worktree, or the issue key of a TICK line at the start of the name", () => {
  const ap = apData();
  assert.equal(lib.autopilotSlug("PROJ-7"), "proj-7");
  assert.equal(lib.autopilotSlug(" #12 "), "12");
  assert.equal(lib.autopilotOn("12-fix-login", ap), true, "its worktree");
  assert.equal(lib.autopilotOn("proj-7-add-export", ap), true, "the key of a TICK line");
  assert.equal(lib.autopilotOn("proj-7", ap), true, "a change named by the key (archive)");
  assert.equal(lib.autopilotOn("proj-70-other", ap), false, "another key with the same start");
  assert.equal(lib.autopilotOn("12-other", ap), false, "a PICK line is only a candidate");
  assert.equal(lib.autopilotOn("login", ap), false);
  assert.equal(lib.autopilotOn("12-fix-login", null), false, "no autopilot in data.js");
  assert.equal(lib.autopilotOn("", ap), false);
});

test("autopilotStrip: the state, the meters, the snapshot, the last tick, every line escaped; the shadow plan present and absent", () => {
  let h = lib.autopilotStrip(apData(), AP_NOW, false, 0);
  assert.match(h, /^<section class="ap wait" aria-label="Autopilot">/);
  assert.ok(h.includes('<span class="lbl">Waiting for the window</span>') && h.includes("<p>opens at 22:00</p>"));
  // the account's limits as the meters (the snapshot), autopilot's own spend as one line under them
  assert.ok(h.includes("<span>Session limit (5 h)</span><b>42.5% · resets 13:30</b>") && h.includes('<s style="left:85%"></s><i style="width:42.5%"></i>'));
  assert.ok(h.includes("<span>Weekly limit</span><b>12% · resets Fri 12:00</b>") && h.includes('<s style="left:80%"></s><i style="width:12%"></i>'));
  assert.ok(h.includes('<p class="ap-acct">Read 5m ago</p>'));
  assert.ok(h.includes('<p class="ap-spend"') && h.includes("Autopilot spent $3.25 of $15.00 in 5 h, $13.25 of $150.00 in 7 days"));
  assert.ok(h.includes("Last tick <time>11:21</time>") && h.includes('<p class="tk">PROJ-7 apply: advanced, spent $1.25</p>'));
  assert.ok(h.includes("&lt;img src=x onerror=alert(1)&gt;") && !h.includes("<img"), "a ticks.log line is escaped");
  assert.ok(h.includes("<details data-aplog><summary>Last 3 ticks.log lines</summary>"), "folded");
  assert.ok(lib.autopilotStrip(apData(), AP_NOW, true, 0).includes("<details open data-aplog>"), "unfolded");
  assert.ok(!h.includes("ap-plan"), "no shadow plan without one");
  // an old snapshot, a stop text with markup, a running tick
  h = lib.autopilotStrip(apData({ stop: "<b>x</b>", snap: Object.assign(apData().snap, { at: AP_NOW - 3600 }) }), AP_NOW, false, 0);
  assert.ok(h.includes('class="ap stop"') && h.includes("&lt;b&gt;x&lt;/b&gt;") && !h.includes("<b>x"));
  assert.ok(h.includes('<div class="ap-m ok old"') && h.includes('<p class="ap-acct old">Read 1h 0m ago</p>'));
  // a window whose reset has passed since the read: its use is unknown, not the old percentage
  h = lib.autopilotStrip(apData({ snap: Object.assign(apData().snap, { h5: 91, h5r: AP_NOW - 120 }) }), AP_NOW, false, 0);
  assert.ok(h.includes("<span>Session limit (5 h)</span><b>? · reset 11:58 passed</b>") && !h.includes("91%"), "no stale percentage");
  assert.ok(h.includes('<div class="ap-m ok old"') && h.includes('<i style="width:0%"></i>'), "grey and empty");
  assert.ok(h.includes("<span>Weekly limit</span><b>12% · resets Fri 12:00</b>"), "the other window keeps its use");
  // near and past autopilot's stop: ochre from 80 % of the stop, red pencil at it; an overspent ledger in red
  h = lib.autopilotStrip(apData({ snap: Object.assign(apData().snap, { h5: 70, d7: 80 }), budget: Object.assign(apData().budget, { h5: 15 }) }), AP_NOW, false, 0);
  assert.ok(h.includes('<div class="ap-m warn"') && h.includes('<div class="ap-m bad"') && h.includes('<p class="ap-spend bad"'));
  assert.ok(lib.autopilotStrip(apData({ lock: ["h", AP_W[0]] }), AP_W[0] + 60, false, 0).startsWith('<section class="ap work run"'));
  // the expiring weekly window: until its reset, never from an old snapshot
  const wk = (o) => lib.autopilotStrip(apData({ snap: Object.assign(apData().snap, { d7: 90, d7stop: 99, d7r: AP_NOW + 3600, d7x: "step" }, o) }), AP_NOW, false, 0);
  assert.ok(wk({}).includes("Expiring weekly window open until 13:00</p>"));
  for (const o of [{ d7x: undefined }, { at: AP_NOW - 3600 }, { d7r: AP_NOW - 60 }]) assert.ok(!wk(o).includes("Expiring weekly window"));
  // a ledger without a snapshot: the account's use is unknown, not zero
  h = lib.autopilotStrip(apData({ snap: null }), AP_NOW, false, 0);
  assert.ok(h.includes('<p class="ap-acct old"') && h.includes("Account use unknown: no rate-limit snapshot yet"));
  // no ledger, no snapshot, no tick
  h = lib.autopilotStrip(apData({ budget: null, snap: null, ticks: [] }), AP_NOW, false, 0);
  assert.ok(h.includes("Account use unknown") && h.includes("No tick of this project in ticks.log yet") && !h.includes("<details"));
  // the shadow plan: the steps in tick order, the next picks, escaped; "for tonight" when the next window starts today
  const shadow = { window: "2026-11-22 22:00", from: AP_NOW - 50000, to: AP_NOW - 47000, ticks: 5,
    steps: [["14", "propose", 4], ["14", "apply", 1.5], ["15<i>", "propose", 8]], est: 13.5, blocked: [["budget-5h", 2]],
    next: [["14", "14-add-export", "apply", "task 2 of 6"], ["15<i>", "15-crash", "spec-review", ""]] };
  h = lib.autopilotStrip(apData({ mode: "shadow", shadow }), AP_NOW, false, 0);
  assert.ok(h.includes("<h3>Shadow plan for tonight<span>window 2026-11-22 22:00, 5 ticks, est $13.50, 2 blocked by limits (budget-5h 2)</span></h3>"));
  assert.ok(h.includes("The last shadow night, in the order of the ticks"));
  assert.ok(h.includes("<li><code>14</code><span class=\"s\">propose</span><span class=\"e\">$4.00</span></li>"));
  assert.ok(h.includes("<code>15&lt;i&gt;</code>") && !h.includes("15<i>"));
  assert.ok(h.includes('<li title="14-add-export"><code>14</code><span class="s">apply</span><span class="e">task 2 of 6</span></li>'));
  assert.ok(h.includes("mode = shadow, autonomy = spec, window 22:00-07:00"));
  // inside the window, the shadow night still running: "tonight so far"
  h = lib.autopilotStrip(apData({ mode: "shadow", shadow: Object.assign({}, shadow, { to: AP_W[0] + 600 }) }), AP_W[0] + 900, false, 0);
  assert.ok(h.includes("Tonight so far") && h.includes('class="ap shadow"'));
  // nothing left to pick, nothing that fitted; a window that starts another day: no "for tonight"
  h = lib.autopilotStrip(apData({ wnext: [AP_NOW + 86400 * 2, AP_NOW + 86400 * 2 + 32400], shadow: Object.assign({}, shadow, { steps: [], next: [], blocked: [] }) }), AP_NOW, false, 0);
  assert.ok(h.includes("<h3>Shadow plan<span>window 2026-11-22 22:00, 5 ticks, est $13.50</span></h3>"));
  assert.ok(h.includes("No step fitted") && h.includes("Nothing left: every issue in the shadow state is delivered or waits for a person"));
});

// ---- autopilot: what waits for a person (human.tsv), the older writer banner
const HU = (items, over) => ({ at: AP_NOW - 60, qat: AP_NOW - 60, idle: 1, items: items || [], ...(over || {}) });
const HROW = (kind, key, over) => [kind, key, "apply", AP_NOW - 3600, "why " + key, "do " + key, "https://git.invalid/" + key, "Title " + key].map((v, i) => (over && over[i] !== undefined ? over[i] : v));
test("autopilotHuman: counted kinds wait, blocked and review (also of an archive MR) are informational; null without the snapshot", () => {
  assert.equal(lib.autopilotHuman(apData()), null);
  assert.equal(lib.autopilotHuman(apData({ human: { items: "x" } })), null);
  const hu = lib.autopilotHuman(apData({ human: HU([HROW("needs-human", "1"), HROW("failed", "2"), HROW("approve", "3"), HROW("blocked-unknown", "4"), HROW("archive", "c"),
    HROW("blocked", "5"), HROW("review", "6"), HROW("archive-review", "c2"), ["short", "row"]]) }));
  assert.equal(hu.count, 5);
  assert.equal(hu.blocked.length, 1);
  assert.deepEqual(hu.review.map(i => i.key), ["6", "c2"]);
  assert.equal(hu.items.length, 8);
  assert.equal(hu.idle, true);
});
test("autopilotState: human after stop, before the window; not in shadow, not while a tick still has work; otherwise the suffix", () => {
  const one = HU([HROW("needs-human", "1"), HROW("review", "6")]);
  let s = lib.autopilotState(apData({ human: one }), AP_NOW, 0);
  assert.equal(s.kind, "human");
  assert.equal(s.label, "Waiting for you · 1");
  assert.ok(s.detail.includes("nothing else to run") && s.detail.includes("window opens at") && s.detail.includes("1 in review"));
  s = lib.autopilotState(apData({ human: one, enabled: false }), AP_NOW, 0);
  assert.equal(s.kind, "stop");
  s = lib.autopilotState(apData({ human: one, mode: "shadow" }), AP_NOW, 0);
  assert.notEqual(s.kind, "human");
  s = lib.autopilotState(apData({ human: HU([HROW("needs-human", "1")], { idle: 0 }) }), AP_NOW, 0);
  assert.equal(s.kind, "wait");
  assert.ok(s.detail.endsWith(" · 1 waiting for you"));
  s = lib.autopilotState(apData({ human: HU([HROW("review", "6")]) }), AP_NOW, 0);
  assert.equal(s.kind, "wait");
  assert.ok(!s.detail.includes("waiting for you"));
});
test("autopilotYou: every text through esc(); a link only for an https url; the informational rows folded and keeping their state", () => {
  const evil = HROW("needs-human", "<b>1</b>", [undefined, undefined, undefined, undefined, "<img src=x onerror=1>", "do <script>", "javascript:alert(1)", "T\"><i>"]);
  const hu = lib.autopilotHuman(apData({ human: HU([evil, HROW("approve", "3"), HROW("blocked", "5"), HROW("archive-review", "c2")]) }));
  let h = lib.autopilotYou(hu, AP_NOW, 0, false);
  assert.ok(!h.includes("<img") && !h.includes("<script") && !h.includes("<b>1") && !h.includes("<i>"));
  assert.ok(h.includes("&lt;b&gt;1&lt;/b&gt;") && !h.includes('href="javascript'));
  assert.ok(h.includes('<a href="https://git.invalid/3"'));
  assert.ok(h.includes("<details data-apyou>") && !h.includes("<details open"));
  assert.ok(h.includes("Not waiting for you: 1 blocked, 1 in review") && h.includes("archive MR in review"));
  h = lib.autopilotYou(hu, AP_NOW, 0, true);
  assert.ok(h.includes("<details open data-apyou>"));
  h = lib.autopilotStrip(apData({ human: HU([HROW("needs-human", "1")]) }), AP_NOW, false, 0);
  assert.ok(h.includes('class="ap human"') && h.includes("Waiting for you · 1") && h.includes('class="ap-you"'));
  h = lib.autopilotStrip(apData(), AP_NOW, false, 0);
  assert.ok(!h.includes("ap-you"));
});
test("boardOlder, olderNote: a banner for 24 hours after an older plugin rebuilt the board, escaped", () => {
  assert.equal(lib.boardOlder({}, AP_NOW), 0);
  assert.equal(lib.boardOlder({ older: AP_NOW - 100 }, AP_NOW), AP_NOW - 100);
  assert.equal(lib.boardOlder({ older: AP_NOW - 86400 }, AP_NOW), 0);
  assert.equal(lib.olderNote({}, AP_NOW, 0), "");
  const h = lib.olderNote({ older: AP_NOW - 100, writer: "2.3.0<i>" }, AP_NOW, 0);
  assert.ok(h.includes("notice older") && h.includes("2.3.0&lt;i&gt;") && !h.includes("<i>"));
});
test("autopilotYou: a neutral count word, the age of the snapshot, dimmed when stopped or in shadow; archive-conflict counts and waits", () => {
  const rows = [HROW("archive-conflict", "c1"), HROW("needs-human", "2")];
  const hu = lib.autopilotHuman(apData({ human: HU(rows, { qat: AP_NOW - 7200 }) }));
  assert.equal(hu.count, 2);
  let h = lib.autopilotYou(hu, AP_NOW, 0, false, false);
  assert.ok(h.includes("2 items · as of ") && !h.includes("issue"));
  assert.ok(h.includes("archive MR conflicts") && !h.includes('class="ap-you dim"'));
  assert.ok(lib.autopilotYou(hu, AP_NOW, 0, false, true).includes('class="ap-you dim"'));
  h = lib.autopilotStrip(apData({ enabled: false, human: HU(rows) }), AP_NOW, false, 0);
  assert.ok(h.includes('class="ap-you dim"'));
  h = lib.autopilotStrip(apData({ mode: "shadow", human: HU(rows) }), AP_NOW, false, 0);
  assert.ok(h.includes('class="ap-you dim"'));
  h = lib.autopilotStrip(apData({ human: HU(rows) }), AP_NOW, false, 0);
  assert.ok(h.includes('class="ap-you"'));
  assert.equal(lib.autopilotState(apData({ human: HU([HROW("archive-conflict", "c1")]) }), AP_NOW, 0).label, "Waiting for you · 1");
});
