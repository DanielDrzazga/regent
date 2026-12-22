// dashboard-lib.js — the pure logic of the board page (templates/dashboard.html): parsing of the artifacts,
// the cycle stage of a change, usage aggregation and the markdown renderer. No DOM, no page state.
//
// Loaded by the page with a plain <script src> (works from file://; scripts/dashboard.sh copies this file next
// to index.html) and by the tests under Node (scripts/tests/dashboard-lib.test.js, run by `make check`).
// One file for both: top-level declarations only — no modules, no build. The plugin itself never runs Node.
"use strict";

// ---------- helpers ----------
function esc(s) {
  return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");
}
// Field value like sdd-check.sh meta_field: "| Field | value |" or "Field: value"; first word unless it has a "/".
function meta(src, field) {
  if (!src) return "";
  for (const raw of src.split("\n")) {
    const line = raw.replace(/\r$/, "").replace(/[*`]/g, "");
    let m = line.match(new RegExp("^\\|\\s*" + field + "\\s*\\|([^|]*)\\|"));
    if (!m) m = line.match(new RegExp("^" + field + ":\\s(.*)$"));
    if (m) { const v = m[1].trim(); return v.includes("/") ? v : v.split(/\s+/)[0]; }
  }
  return "";
}
// v when it starts with a "YYYY-MM-DD" date, else "" — a legacy "Date" row of a proposal, not the header of its
// decisions table ("| Date | Type | …").
function dated(v) { return /^\d{4}-\d{2}-\d{2}/.test(v || "") ? v : ""; }
function days(a, b) {
  const da = Date.parse(a), db = b ? Date.parse(b) : Date.now();
  return isNaN(da) || isNaN(db) ? null : Math.max(0, Math.round((db - da) / 86400000));
}
function stripComments(src) { return src.replace(/<!--[\s\S]*?-->/g, ""); }
// stripComments with a map back to the source: { text, map }, map[i] = the line of src (from 1) where line i of text
// (from 0) starts — a comment that spans lines takes them out, the line after it keeps its own number.
function stripCommentsMap(src) {
  const re = /<!--[\s\S]*?-->/g, map = [1];
  let text = "", at = 0, line = 1, m;
  const keep = (s) => { text += s; for (let k = s.indexOf("\n"); k >= 0; k = s.indexOf("\n", k + 1)) map.push(++line); };
  while ((m = re.exec(src))) {
    keep(src.slice(at, m.index));
    line += (m[0].match(/\n/g) || []).length;
    at = m.index + m[0].length;
  }
  keep(src.slice(at));
  return { text, map };
}
function plural2(n, word) { return `${n} ${word}${n === 1 ? "" : "s"}`; }
function fk(n) { n = +n || 0; return n >= 1e6 ? (n / 1e6).toFixed(1) + "M" : n >= 1e3 ? Math.round(n / 1e3) + "k" : String(n); }
function fdur(s) { s = Math.round(+s || 0); return s >= 3600 ? Math.floor(s / 3600) + "h " + Math.floor((s % 3600) / 60) + "m" : s >= 60 ? Math.floor(s / 60) + "m" : s + "s"; }
function fusd(c) { return c === null || c === undefined || c === "" || isNaN(+c) ? "?" : "$" + (+c).toFixed(2); }
// Epoch seconds as "YYYY-MM-DD HH:MM" in the browser's time zone; off: minutes east of UTC instead (tests, UTC = 0).
function fdate(epoch, off) {
  if (off === undefined) off = -new Date(epoch * 1000).getTimezoneOffset();
  const d = new Date((epoch + off * 60) * 1000), p = (x) => String(x).padStart(2, "0");
  return `${d.getUTCFullYear()}-${p(d.getUTCMonth() + 1)}-${p(d.getUTCDate())} ${p(d.getUTCHours())}:${p(d.getUTCMinutes())}`;
}
// A "YYYY-MM-DD HH:MM" time in UTC (the runs of usage.md) in the browser's time zone, or at off (see fdate).
// Anything else is returned as it is.
function localTime(utc, off) {
  const m = String(utc || "").match(/^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/);
  return m ? fdate(Date.UTC(+m[1], m[2] - 1, +m[3], +m[4], +m[5]) / 1000, off) : utc;
}

// ---------- usage (scripts/usage.sh: R/M records live, usage.md in the archive) ----------
// One shape for both: total (numbers), runs and models (display strings).
function usageMap(txt) {
  const runs = {}, by = {}, lines = (txt || "").split("\n").map(l => l.split("\t"));
  let asof = "";
  for (const f of lines) {
    if (f[0] === "P") asof = f[1];
    // a run once: a record repeated (a usage.sh cache of an older parse) is no second run with no calls
    if (f[0] !== "R" || runs[f[1]]) continue;
    runs[f[1]] = { change: f[2], cmd: f[3], ver: f[4], start: +f[6], end: +f[7] || 0, agent: f[10] || "", active: +f[8], prompts: +f[9], calls: 0, tin: 0, tcw: 0, tcr: 0, tout: 0, cost: 0, unknown: false, models: [], aruns: {}, auncounted: false };
    (by[f[2]] = by[f[2]] || []).push(runs[f[1]]);
  }
  for (const f of lines) {
    const r = f[0] === "M" && runs[f[1]];
    if (!r) continue;
    const x = { cmd: r.cmd, model: f[2], effort: f[3], agent: f[4], calls: +f[5], tin: +f[6], tcw: +f[7] + +f[8], tcr: +f[9], tout: +f[10], cost: +f[11] };
    r.models.push(x);
    for (const k of ["calls", "tin", "tcw", "tcr", "tout"]) r[k] += x[k];
    if (x.cost < 0) r.unknown = true; else r.cost += x.cost;
    // agent runs (the last column): "-" or missing = a session parsed by an older usage.sh, not countable
    if (x.agent === "main") continue;
    if (/^\d+$/.test(f[12] || "")) { if (+f[12]) r.aruns[x.agent] = (r.aruns[x.agent] || 0) + +f[12]; } else r.auncounted = true;
  }
  const out = {};
  for (const [ch, rs] of Object.entries(by)) {
    rs.sort((a, b) => a.start - b.start);
    const total = { cost: 0, active: 0, prompts: 0, calls: 0, tin: 0, tcw: 0, tcr: 0, tout: 0, runs: rs.length };
    for (const r of rs) for (const k of ["cost", "active", "prompts", "calls", "tin", "tcw", "tcr", "tout"]) total[k] += r[k];
    total.regent = [...new Set(rs.map(r => r.ver).filter(Boolean))].join("/");
    // the run with the latest call: liveRun() tells whether it still runs
    const last = rs.reduce((a, r) => (r.end > a.end ? r : a), rs[0]);
    // subagent runs per command and agent, over the runs that could be counted
    const agents = [], counted = rs.filter(r => !r.auncounted);
    for (const r of counted) for (const [agent, n] of Object.entries(r.aruns)) {
      const a = agents.find(x => x.cmd === r.cmd && x.agent === agent);
      if (a) a.runs += n; else agents.push({ cmd: r.cmd, agent, runs: n });
    }
    // per command its runs and cost, in the order the commands first ran: [cmd, runs, cost] as "cmdcost" of data.js
    const cmds = [];
    for (const r of rs) {
      const c = String(r.cmd || "").replace(/^\/regent:/, ""), x = cmds.find(y => y[0] === c);
      if (x) { x[1]++; x[2] += r.cost; } else cmds.push([c, 1, r.cost]);
    }
    out[ch] = {
      cmds, agents, agentsKnown: counted.length > 0, agentsPartial: counted.length > 0 && counted.length < rs.length,
      total, asof, live: true,
      latest: { cmd: last.cmd, start: last.start, end: last.end, agent: last.agent },
      runs: rs.map(r => ({ start: fdate(r.start), cmd: r.cmd, ver: r.ver || "?", active: fdur(r.active), prompts: r.prompts, calls: r.calls, tin: fk(r.tin), tcw: fk(r.tcw), tcr: fk(r.tcr), tout: fk(r.tout), cost: fusd(r.cost) + (r.unknown ? " + ?" : "") })),
      models: aggModels(rs.flatMap(r => r.models)).map(x => ({ cmd: x.cmd, model: x.model, effort: x.effort, agent: x.agent, calls: x.calls, tin: fk(x.tin), tcw: fk(x.tcw), tcr: fk(x.tcr), tout: fk(x.tout), cost: x.cost < 0 ? "?" : fusd(x.cost) })),
    };
  }
  return out;
}
// One row per command, model, effort and agent over all runs (the Runs table has the per-run split), costliest first.
function aggModels(list) {
  const by = new Map();
  for (const x of list) {
    const k = [x.cmd, x.model, x.effort, x.agent].join("\t");
    const a = by.get(k) || by.set(k, { ...x, calls: 0, tin: 0, tcw: 0, tcr: 0, tout: 0, cost: 0 }).get(k);
    for (const f of ["calls", "tin", "tcw", "tcr", "tout"]) a[f] += x[f];
    a.cost = a.cost < 0 || x.cost < 0 ? -1 : a.cost + x.cost;
  }
  return [...by.values()].sort((a, b) => b.cost - a.cost);
}
function usageFromMd(src) {
  if (!src) return null;
  const n = (k) => +meta(src, k) || 0;
  const total = { cost: n("Cost USD"), active: n("Active seconds"), runs: n("Runs"), prompts: n("Prompts"), calls: n("Calls"),
    tin: n("Input tokens"), tcw: n("Cache write tokens"), tcr: n("Cache read tokens"), tout: n("Output tokens"), regent: meta(src, "Regent") };
  // "## Agent runs" (written by usage.sh after the tables above): the agent runs per command and agent — the subagent budget, as usageMap
  // counts it. Without the section (an older usage.md) nothing is counted: no budget. "Lower bound:" = partial.
  const runs = [], models = [], agents = [];
  let sec = "", agentsKnown = false, agentsPartial = false;
  for (const l of src.split("\n")) {
    if (/^## /.test(l)) { sec = l.slice(3).trim(); if (sec === "Agent runs") agentsKnown = true; continue; }
    if (sec === "Agent runs" && /^Lower bound:/.test(l)) agentsPartial = true;
    if (!/^\|/.test(l) || /^\|\s*-/.test(l)) continue;
    const c = cells(l).map(x => x.replace(/`/g, ""));
    if (c.length === 11 && /^\d{4}-\d{2}-\d{2}/.test(c[0])) runs.push({ start: localTime(c[0]), cmd: c[1], ver: c[2], active: c[3], prompts: c[4], calls: c[5], tin: c[6], tcw: c[7], tcr: c[8], tout: c[9], cost: c[10] });
    if (c.length === 10 && /^\/regent:/.test(c[0])) models.push({ cmd: c[0], model: c[1], effort: c[2], agent: c[3], calls: c[4], tin: c[5], tcw: c[6], tcr: c[7], tout: c[8], cost: c[9] });
    if (sec === "Agent runs" && c.length === 3 && /^\/regent:/.test(c[0]) && /^\d+$/.test(c[2])) agents.push({ cmd: c[0], agent: c[1], runs: +c[2] });
  }
  return { total, runs, models, agents, agentsKnown, agentsPartial: agentsKnown && agentsPartial, asof: meta(src, "Prices"), live: false };
}

// ---------- time on the board: the run going on now, idle changes ----------
// A run is live while its last call is younger than LIVE_SECS, measured against the browser clock when the page
// renders — the label goes away by itself when the builds stop. u: the usage of a change (usageMap), now: ms.
const LIVE_SECS = 60;
function liveRun(u, now) {
  const l = u && u.latest, t = now / 1000;
  if (!l || !l.end || t - l.end >= LIVE_SECS || l.end - t > LIVE_SECS) return null;
  const cmd = String(l.cmd || "").replace(/^\/regent:/, ""), agent = l.agent && l.agent !== "main" ? l.agent : "";
  const secs = Math.max(0, Math.round(t - (l.start || l.end)));
  // whole minutes: the label changes (and the board renders again) once a minute, not on every poll
  return { cmd, secs, agent, text: [cmd, "running " + (secs < 60 ? "<1m" : fdur(secs)), agent].filter(Boolean).join(" · ") };
}
// The idle threshold in days from data.js (REGENT_BOARD_IDLE of dashboard.sh): a whole number, 0 = no warning.
const IDLE_DAYS = 7;
function idleThreshold(v) { return /^\d+$/.test(String(v)) ? +v : IDLE_DAYS; }
// Whole days since updated ("YYYY-MM-DD", the last activity of the change — activity()), by the calendar of the
// browser at now (ms); null without a date. A date ahead of the clock counts as 0.
function idleDays(updated, now) {
  const m = String(updated || "").match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (!m) return null;
  const d = new Date(now), today = Date.UTC(d.getFullYear(), d.getMonth(), d.getDate());
  return Math.max(0, Math.round((today - Date.UTC(+m[1], m[2] - 1, +m[3])) / 86400000));
}
// What the card says: "idle N days" from the first whole day, warn at the threshold (0: never); null otherwise.
function idleInfo(updated, now, threshold) {
  const n = idleDays(updated, now);
  if (!n) return null;
  return { days: n, text: "idle " + plural2(n, "day"), warn: threshold > 0 && n >= threshold };
}
// The last activity of an active change, as a day of the browser calendar: the newest of its last commit
// (c.updated, "YYYY-MM-DD"), the modification time of its newest file (c.touched, epoch seconds — the only one when
// ai/ is not committed) and the end of its last run (usage.latest.end, epoch seconds). { date, what } — what is
// "commit", "file edit" or "run", the first of them on a tie; null without any. The card and the panel model alike.
const ACTIVITY = ["commit", "file edit", "run"];
function activity(m) {
  const c = (m && m.c) || {}, end = m && m.usage && m.usage.latest ? +m.usage.latest.end : 0;
  const day = (t) => (t > 0 ? fdate(t).slice(0, 10) : "");
  const dates = [/^\d{4}-\d{2}-\d{2}$/.test(c.updated || "") ? c.updated : "", day(+c.touched || 0), day(end || 0)];
  let at = -1;
  dates.forEach((d, i) => { if (d && (at < 0 || d > dates[at])) at = i; });
  return at < 0 ? null : { date: dates[at], what: ACTIVITY[at] };
}
// The order of the cards in a lane: by "" what waits on you first, then by name; by "idle" the longest idle
// first (a change without any activity date last), then by name. Returns a new array.
function sortLane(items, by, now) {
  const idle = (m) => { const a = activity(m), n = a ? idleDays(a.date, now) : null; return n === null ? -1 : n; };
  return items.slice().sort((a, b) => (by === "idle" ? idle(b) - idle(a) : waits(b) - waits(a)) || a.name.localeCompare(b.name));
}
// The tab title and its icon: the number of changes waiting on you leads the title; the icon gets a dot.
function boardTitle(project, n) {
  return (n > 0 ? `(${n}) ` : "") + "Regent board" + (project ? " · " + project : "");
}
function faviconHref(dot) {
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><rect x="2" y="2" width="28" height="28" rx="7" fill="#1d1b2c"/>' +
    '<path d="M9 23V9h7.5a4.5 4.5 0 0 1 0 9H9m7.5 0 5 5" fill="none" stroke="#f5f4ef" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>' +
    (dot ? '<circle cx="25" cy="7" r="6.5" fill="#7c55d8" stroke="#ffffff" stroke-width="2"/>' : "") + "</svg>";
  return "data:image/svg+xml," + encodeURIComponent(svg);
}

// ---------- parsing ----------
function parseTasks(src) {
  const out = { list: [], size: "" };
  if (!src) return out;
  let grp = "", fence = false;
  for (const raw of src.split("\n")) {
    const l = raw.replace(/\r$/, "");
    if (/^\s*(```|~~~)/.test(l)) { fence = !fence; continue; }
    if (fence) continue;
    let m = l.match(/^## (.*)$/);
    if (m) { grp = m[1].trim(); continue; }
    m = l.match(/Size:\s*([SML])\b/);
    if (m) out.size = m[1];
    m = l.match(/^\s*- \[(.?)\]\s*(.*)$/);
    if (!m) continue;
    const txt = m[2];
    const id = (txt.match(/T-\d+/) || [""])[0];
    const tag = (txt.match(/\[(BE|FE|DB)\]/) || ["", ""])[1];
    const hash = (txt.match(/commit:\s*([0-9a-f]{7,40})/) || ["", ""])[1];
    const reqs = [...new Set(txt.match(/(REQ|INV)-\d+/g) || [])];
    let title = txt.replace(/^(T-\d+)\s*:?\s*/, "").replace(/\[(BE|FE|DB)\]\s*/, "").replace(/✅.*$/, "");
    title = title.split(/\s+[—–]\s+/)[0].trim();
    out.list.push({ done: m[1] === "x" || m[1] === "X", id, tag, hash, reqs, title, grp });
  }
  return out;
}
// Legacy "Etap" (since 1.4.0): may be removed in 1.6.0 — docs/roadmap.md.
// One run per stage table ("| # | Stage | Status |", legacy "Etap"): /regent:verify appends a re-verify section
// with its own table, often of only the stages it repeated. Title, verdict and date come from the section.
// A section heading "Re-verify 2 — 2026-11-18 note" or "Run 1 — 2026-11-18" (legacy "Ponowna weryfikacja 2"; bare
// "2026-11-18"): the label repeats the "Run N" of the header, so it is dropped; the date moves next to the verdict,
// the note stays the title. own: the heading is Run 1's own section.
function runHeading(h) {
  const m = h.match(/^(?:re-?verify|ponowna weryfikacja|run)\s+(\d+)\s*(?:[—–:-]\s*)?(?:(\d{4}-\d{2}-\d{2})\b)?\s*(?:[—–:-]\s*)?(.*)$/i);
  if (m) return { title: m[3].trim(), date: m[2] || "", own: /^run/i.test(h) && m[1] === "1" };
  const b = h.match(/^(\d{4}-\d{2}-\d{2})\s*(?:[—–:-]\s*)?(.*)$/);
  return b ? { title: b[2].trim(), date: b[1] } : { title: h, date: "" };
}
function parseRuns(src) {
  const runs = [];
  if (!src) return runs;
  let head = "", headDate = "", headOwn = false, verdict = "", date = "", cur = null;
  for (const raw of stripComments(src).split("\n")) {
    const h = raw.match(/^#{1,4}\s+(.*)/);
    if (h) { const r = /^Verification:/i.test(h[1]) ? { title: "", date: "" } : runHeading(h[1].trim()); head = r.title; headDate = r.date; headOwn = !!r.own; verdict = ""; date = ""; cur = null; continue; }
    const v = raw.match(/^\**Verdict\**:\**\s*(.+)/i);
    if (v) { verdict = v[1].replace(/\*/g, "").trim(); continue; }
    const d = raw.match(/^\**(?:Date|Data)\**:\**\s*(.+)/i);
    if (d) { date = d[1].replace(/\*/g, "").trim(); continue; }
    if (/^\|\s*#\s*\|/.test(raw)) { cur = { title: head, verdict, date: date || headDate, own: headOwn, stages: [] }; runs.push(cur); continue; }
    const m = cur && raw.match(/^\|\s*(\d+)\s*\|([^|]*)\|([^|]*)\|/);
    if (!m) { if (cur && !/^\|/.test(raw)) cur = null; continue; }
    const status = m[3].trim();
    cur.stages.push({ n: +m[1], name: m[2].trim(), status, k: stageKind(status) });
  }
  const out = runs.filter(r => r.stages.length);
  // With several rounds the top header describes the LATEST one (verify overwrites it), so it is not Run 1's. Run 1
  // keeps its own "## Run 1 — date" section; an older file has none, and Run 1 then gets the verdict of its own stage
  // table (a 🔴/❌ stage fails it, 🟡 does not block) and no date.
  if (out.length > 1 && !out[0].own) { const r = out[0]; r.verdict = r.stages.some(s => s.k === "bad") ? "FAIL" : "PASS"; r.date = ""; r.derived = true; }
  return out;
}
// The current state of every stage: the result of the latest run that checked it.
function currentStages(runs) {
  const by = {};
  runs.forEach((r, i) => r.stages.forEach(s => { by[s.n] = { ...s, run: i + 1 }; }));
  return Object.keys(by).map(Number).sort((a, b) => a - b).map(n => by[n]);
}
// The failed stages of every run, [run, stage number, stage name] — the "vfail" summary field.
function failedStages(runs) {
  return runs.flatMap((r, i) => r.stages.filter(s => s.k === "bad").map(s => [i + 1, s.n, s.name]));
}
function stageSummary(st) {
  const c = { ok: 0, warn: 0, bad: 0, na: 0 }; st.forEach(s => { c[s.k || "na"] = (c[s.k || "na"] || 0) + 1; });
  return `Verification stages: ${c.ok} passed, ${c.warn} with warnings, ${c.bad} failed, ${c.na} not applicable`;
}
// The first marker in the status decides: "✅ 0 failing, 🟡 2 notes" passed, its notes do not fail it.
// Words count only as whole words, so "failing" or "okay" in a note is not a marker.
function stageKind(s) {
  const kinds = [["bad", /❌|🔴|\b(?:FAIL|BLOCK)\b/i], ["warn", /⚠|🟡|\bWARN\b/i], ["ok", /✅|\b(?:PASS|OK)\b/i], ["na", /\bN\/A\b/i]];
  let best = "", at = Infinity;
  for (const [k, re] of kinds) { const m = re.exec(s); if (m && m.index < at) { at = m.index; best = k; } }
  return best;
}
function parseDecisions(src) {
  const out = [];
  if (!src) return out;
  const body = stripComments(src);
  const i = body.search(/^## (?:Decisions and assumptions|Decyzje i za\u0142o\u017cenia)/m);  // legacy Polish heading (since 1.4.0): may be removed in 1.6.0 — docs/roadmap.md
  if (i < 0) return out;
  const sec = body.slice(i).split(/\n## /)[0];
  for (const raw of sec.split("\n")) {
    if (!/^\|\s*\d{4}-\d{2}-\d{2}\s*\|/.test(raw)) continue;
    const c = cells(raw);
    if (c.length >= 4 && /^\p{Lu}+$/u.test(c[1])) out.push({ date: c[0], type: c[1], issue: c[2], res: c[3] });
  }
  return out;
}
function firstHeading(src) {
  if (!src) return "";
  const m = stripComments(src).match(/^### Summary\s*\n+([^\n#|][^\n]*)/m) || stripComments(src).match(/^### What is the problem\?\s*\n+([^\n#|][^\n]*)/m);
  return m && !/^\[/.test(m[1].trim()) ? m[1].trim() : "";
}

// "sha<TAB>date<TAB>subject" lines → lookup by the first 7 characters (tasks.md records short hashes).
function commitMap(txt) {
  const map = {};
  for (const l of (txt || "").split("\n")) {
    const [h, d, ...s] = l.split("\t");
    if (h && d) map[h.slice(0, 7)] = { date: d, subj: s.join("\t"), full: h };
  }
  return { get: (h) => map[(h || "").slice(0, 7)] };
}

// ---------- health (sdd-check.sh change, cached per change by scripts/dashboard.sh) ----------
// The chip of a card from the counts in its summary, h = [errors, warnings]; null when the change is clean.
function healthInfo(h) {
  const e = Math.max(0, Math.floor(+(h && h[0]) || 0)), w = Math.max(0, Math.floor(+(h && h[1]) || 0));
  if (!e && !w) return null;
  return { errors: e, warnings: w, kind: e ? "bad" : "warn", text: [e && plural2(e, "error"), w && plural2(w, "warning")].filter(Boolean).join(", ") };
}
// The SDD directory of the project ("sdd" of data.js, dir in .claude/regent.conf): a valid relative path, else "ai".
function sddDir(v) {
  return typeof v === "string" && /^[A-Za-z0-9._-]+(\/[A-Za-z0-9._-]+)*$/.test(v) && !/(^|\/)(\.|\.\.|\.git)(\/|$)/.test(v) ? v : "ai";
}
// The ERROR / WARN lines of active/<dir>.js for the panel: { level, file, line, text }. file is the path inside
// the change ("tasks.md", "specs/auth.md") when the line names one — the panel opens it — else "". sdd: the SDD
// directory the lines start with (sddDir).
function parseHealth(txt, sdd) {
  const out = [];
  const pre = sddDir(sdd).replace(/[.]/g, "\\.").replace(/\//g, "\\/");
  const re = new RegExp("^" + pre + "\\/changes\\/[^/\\s]+\\/([^\\s:]+\\.md)(?::(\\d+))?:?\\s+(.*)$");
  for (const l of String(txt || "").split(/\r?\n/)) {
    const m = l.match(/^(ERROR|WARN)\s+(.*)$/);
    if (!m) continue;
    const at = m[2].match(re);
    out.push(at ? { level: m[1], file: at[1], line: at[2] ? +at[2] : 0, text: at[3] } : { level: m[1], file: "", line: 0, text: m[2] });
  }
  return out;
}

// ---------- preflight (sdd-check.sh preflight, full builds only, cached per change by scripts/dashboard.sh) ----------
// The stages whose changes the board checks for REQ number collisions — Propose (a proposal with any Status but
// Rejected) and Approved before the first task. A cached answer of a change that moved on is not shown.
const PREFLIGHT_STAGES = ["draft", "hotfix", "status", "ready"];
// p = the "preflight" summary field, [errors, warnings]; null when the change is clean or past its Approved stage.
function preflightInfo(p, stage) {
  return PREFLIGHT_STAGES.includes(stage) ? healthInfo(p) : null;
}
// The stages of a change still being written — no proposal yet, or a proposal (or a /regent:hotfix stub) in
// Status Draft: a missing design.md, tasks.md or delta and template placeholders are expected there, so the
// health chip stays muted. Board-only; sdd-check.sh reports the same lines.
const DRAFT_STAGES = ["incomplete", "draft", "hotfix"];
// The one health chip of a card: the counts of sdd-check.sh change and preflight together, the tooltip apart.
// A change in DRAFT_STAGES gets a muted chip, "draft: N to fill" (every health line and preflight warning), unless
// preflight found an error (a REQ number collision is no unfinished part) — the full chip returns once the change
// leaves those stages. draft: true for the muted one.
function healthChip(m) {
  const h = m.health, p = m.preflight;
  if (!h && !p) return null;
  const sum = healthInfo([(h ? h.errors : 0) + (p ? p.errors : 0), (h ? h.warnings : 0) + (p ? p.warnings : 0)]);
  const dir = m.c && m.c.dir ? " " + m.c.dir : "";
  sum.title = [h && `sdd-check.sh change${dir}: ${h.text}`, p && `sdd-check.sh preflight${dir}: ${p.text}`].filter(Boolean).join("; ") + " — the lines are in the panel";
  sum.draft = DRAFT_STAGES.includes(m.stage) && !(p && p.errors);
  if (sum.draft) {
    sum.kind = "muted";
    sum.text = "draft: " + (sum.errors + sum.warnings) + " to fill";
    sum.title += "; expected while the change is a draft — the full chip returns once it leaves the draft";
  }
  return sum;
}

// ---------- stale archive (sdd-check.sh stale, full builds only, cached by scripts/dashboard.sh) ----------
// st = the "stale" field of data.js: per archive directory (2026-11-12-name; a cache written before sdd-check.sh
// named the directory: per name) the lines of sdd-check.sh stale — "<hash> <date>
// <subject>" per commit that changed a file of its "Affected Files" later outside the SDD cycle (the first 5), then
// "… and N more commits outside the cycle"; any other line (a failed git log) is kept as it is. a = the archived
// change ({ name, dir }). The marker of its archive row and the list of its panel; null when nothing moved.
// Board-only: /regent:status --drift reports the same lines.
function staleInfo(st, a) {
  const own = (k) => (st && typeof st === "object" && k && Object.prototype.hasOwnProperty.call(st, k) && Array.isArray(st[k]) ? st[k] : []);
  // the directory maps exactly; the name only when no line names the directory (an older cache)
  const lines = !a ? [] : own(a.dir).length ? own(a.dir) : own(a.name);
  const commits = [], other = [];
  let more = 0;
  for (const l of lines) {
    const s = String(l);
    let m = s.match(/^([0-9a-f]{7,40}) (\d{4}-\d{2}-\d{2}) (.*)$/);
    if (m) { commits.push({ hash: m[1], date: m[2], subj: m[3] }); continue; }
    m = s.match(/^… and (\d+) more commits?\b/);
    if (m) { more += +m[1]; continue; }
    other.push(s);
  }
  const n = commits.length + more;
  if (!n && !other.length) return null;
  return {
    n, commits, more, other,
    text: n ? plural2(n, "commit") + " outside the cycle" : "not checked",
    title: n ? `${plural2(n, "commit")} changed its Affected Files after the archive, outside the SDD cycle — the main spec may no longer describe the code` : other.join("; "),
  };
}

// ---------- overlap (sdd-check.sh overlap, one answer for all active changes, cached by scripts/dashboard.sh) ----------
// o = the "overlap" summary field of data.js: per other active change [name, how many items they share] — what the
// card needs. lists = the "overlap" of active/<dir>.js, loaded with the files: per other change [name, [the first 6
// items], how many] — a REQ, "INV-1…3 in <domain>" or a path of Affected Files — for the panel and, once loaded, the
// card's tooltip. (An entry of o in that longer form, a board built before the lists moved, gives its items too.)
// The flag of a card and the list of the panel: { text, title, list: [{ name, n, items, more }] }; null when the
// change shares nothing. Board-only: /regent:status does not report it.
function overlapInfo(o, lists) {
  if (!Array.isArray(o)) return null;
  const full = {};
  if (Array.isArray(lists)) for (const e of lists) if (Array.isArray(e) && typeof e[0] === "string" && Array.isArray(e[1])) full[e[0]] = e;
  const list = [];
  for (const e of o) {
    if (!Array.isArray(e) || typeof e[0] !== "string" || !e[0]) continue;
    const f = Object.prototype.hasOwnProperty.call(full, e[0]) ? full[e[0]] : Array.isArray(e[1]) ? e : null;
    const items = f ? f[1].map(String) : [];
    const n = Math.max(items.length, Math.floor(+(Array.isArray(e[1]) ? e[2] : e[1]) || 0));
    list.push({ name: e[0], n, items, more: n - items.length });
  }
  if (!list.length) return null;
  const names = list.map(x => x.name);
  return {
    text: "overlaps " + (names.length > 2 ? names[0] + " and " + (names.length - 1) + " more" : names.join(", ")),
    title: list.map(x => x.name + (x.items.length ? ": " + x.items.join(", ") + (x.more ? " and " + x.more + " more" : "") : x.n ? ": " + plural2(x.n, "shared item") : "")).join("; "),
    list,
  };
}

// Tasks per layer, in the order the layers first appear: [tag, done, total]; a task without a tag counts as BE.
function layersOf(list) {
  const by = new Map();
  for (const t of list) { const k = t.tag || "BE"; const v = by.get(k) || by.set(k, [k, 0, 0]).get(k); v[2]++; if (t.done) v[1]++; }
  return [...by.values()];
}
// Values a template left unfilled are dropped, then the stage of the change is added — the same for both models.
function finish(m) {
  if (!/^(feature|bugfix|refactor)$/.test(m.type)) m.type = m.type && !m.type.includes("/") ? m.type : "";
  if (m.ticket && (/^(NONE|-)$/i.test(m.ticket) || m.ticket.includes("["))) m.ticket = "";
  if (m.created && !/^\d{4}-\d{2}-\d{2}$/.test(m.created)) m.created = "";
  Object.assign(m, stageOf(m));
  // preflight after the stage: only a change in Propose / Approved shows it
  m.preflight = preflightInfo(m.pf, m.stage);
  delete m.pf;
  return m;
}
// The card of an active change, from its summary in data.js (CHANGE_AWK of scripts/dashboard.sh wrote every
// field): the board view reads no file. s.sig is the signature of active/<dir>.js, which holds the files.
// live: the usage the hooks measured for this change (usageMap).
function cardModel(s, live) {
  return finish({
    key: s.place + "/" + s.dir, c: s, name: s.name, place: s.place,
    type: s.type || "", status: s.status || "", ticket: s.ticket || "", created: s.created || "", origin: s.origin || "", summary: s.summary || "",
    done: +s.done || 0, total: +s.total || 0, size: s.size || "", layers: s.layers || [], todo: s.todo || "",
    hasProposal: !!s.proposal, hasVerification: !!s.verification,
    verdict: s.verdict || "", vdate: s.vdate || "", drift: s.drift || 0, health: healthInfo(s.health), overlap: overlapInfo(s.overlap), vruns: +s.vruns || 0,
    pf: s.preflight,
    stages: (s.stages || []).map(([n, name, status, run]) => ({ n, name, status, k: stageKind(status), run })),
    vfail: Array.isArray(s.vfail) ? s.vfail : [],
    usage: live || null,
  });
}
// What the panel does with the files of an active change: det is what active/<dir>.js gave last ({ sig, files,
// commits } or { sig, error }), sig the signature data.js names now. "load": nothing to show yet;
// "stale": show det and load the new file; "ready"; "error": the file of this signature did not load.
function fileState(det, sig) {
  if (!det) return "load";
  if (det.sig === sig) return det.error ? "error" : "ready";
  return det.error ? "load" : "stale";
}

// The full model of a change, from its files — what the side panel shows (active/<dir>.js, archive/<dir>.js).
// live: the usage the hooks measured for this change (usageMap), used when the change has no usage.md.
// Not in the files: c.drift, c.health, c.preflight and c.overlap (the summary of data.js), c.checks, c.pchecks and
// c.overlaps (the health and preflight lines and the overlap lists of active/<dir>.js).
function model(c, commits, live) {
  const f = {};
  for (const [p, body] of c.files) f[p] = body;
  const p = f["proposal.md"], v = f["verification.md"];
  const tasks = parseTasks(f["tasks.md"]);
  const done = tasks.list.filter(t => t.done).length, total = tasks.list.length;
  const todo = tasks.list.find(t => !t.done);
  const runs = parseRuns(v);
  return finish({
    key: c.place + "/" + c.dir, c, f, name: c.name, place: c.place,
    type: meta(p, "Type") || meta(p, "Typ"), status: meta(p, "Status"), ticket: meta(p, "Ticket"),
    // legacy "Data utworzenia", "Date" and "Data" (older proposals): may be removed in 1.6.0 — docs/roadmap.md
    created: meta(p, "Created") || meta(p, "Data utworzenia") || dated(meta(p, "Date")) || dated(meta(p, "Data")), origin: meta(p, "Origin"), summary: firstHeading(p),
    tasks, done, total, size: tasks.size, layers: layersOf(tasks.list), todo: todo ? todo.id : "", commits,
    hasProposal: !!p, hasVerification: !!v,
    // legacy "Data:" of the verification header: may be removed in 1.6.0 — docs/roadmap.md
    verdict: meta(v, "Verdict"), vdate: meta(v, "Date") || meta(v, "Data"), vhead: meta(v, "Commit HEAD"),
    runs, vruns: runs.length, stages: currentStages(runs), vfail: failedStages(runs), decisions: parseDecisions(p), drift: c.drift || 0,
    health: healthInfo(c.health), checks: parseHealth(c.checks, c.sdd), overlap: overlapInfo(c.overlap, c.overlaps),
    pf: c.preflight, pchecks: parseHealth(c.pchecks, c.sdd),
    // archived: usage.md from /regent:archive; without it (moved by hand) the measurement the hooks kept
    usage: (c.place === "archive" && usageFromMd(f["usage.md"])) || live || null,
  });
}

// ---------- cycle time per stage (the panel; board-only) ----------
// Days per step of the cycle from the dates the files and commits already hold: Propose = Created → the first task
// commit, Apply = the first → the last task commit, Verify = the last task commit → the verification Date (the
// header line, which describes the latest round), Close = the verification Date → the archive date. The step the
// change is at (its column) runs until today, by the calendar of the browser at now (ms); later steps have no
// time yet. A step without both ends has no time (days null); one whose end is before its start counts 0.
// total: Created → the archive date, or today while the change is active. null when no step and no total has a time.
const CYCLE_STEPS = [["propose", "Propose"], ["apply", "Apply"], ["verify", "Verify"], ["close", "Close"]];
function cycleTimes(m, now) {
  const day = (s) => { const x = String(s || "").match(/^(\d{4})-(\d{2})-(\d{2})/); return x ? x[0] : ""; };
  const span = (a, b) => (a && b ? Math.max(0, Math.round((Date.parse(b) - Date.parse(a)) / 86400000)) : null);
  const dates = (m.tasks ? m.tasks.list : []).filter(t => t.done && t.hash && m.commits).map(t => m.commits.get(t.hash)).map(c => day(c && c.date)).filter(Boolean).sort();
  const ends = [day(m.created), dates[0] || "", dates[dates.length - 1] || "", day(m.vdate), m.place === "archive" ? day(m.c && m.c.archived) : ""];
  // the step the change is at: Approved counts to Propose (no task commit yet); an archived change is at none
  const at = { propose: 0, ready: 0, apply: 1, verify: 2, close: 3 }[m.col];
  const open = at !== undefined;
  const steps = CYCLE_STEPS.map(([id, label], i) => {
    const s = { id, label, from: ends[i], to: "", days: null, open: false, text: "" };
    if (open && i > at) s.from = "";
    else if (open && i === at) { s.open = true; s.days = s.from ? idleDays(s.from, now) : null; }
    else { s.to = ends[i + 1]; s.days = span(s.from, s.to); }
    if (s.days !== null) s.text = plural2(s.days, "day") + (s.open ? " so far" : "");
    return s;
  });
  const total = !ends[0] ? null : open ? idleDays(ends[0], now) : span(ends[0], ends[4]);
  if (total === null && steps.every(s => s.days === null)) return null;
  return { steps, total, open, text: total === null ? "" : plural2(total, "day") + (open ? " so far" : "") };
}

// ---------- subagent budget (context/sdd.md → Subagent budget; the panel; board-only) ----------
// The ceiling per change size: the high end of each command's range and the whole cycle, in subagent runs.
// scripts/framework-lint.sh reads the lines between the two markers and compares them with the table in
// context/sdd.md — a difference fails `make check`. One size per line.
// budget-table:begin
const BUDGET = {
  S: { propose: 3, apply: 1, verify: 3, archive: 1, cycle: 8 },
  M: { propose: 3, apply: 3, verify: 4, archive: 1, cycle: 11 },
  L: { propose: 5, apply: 6, verify: 6, archive: 1, cycle: 18 },
};
// budget-table:end
// Subagent runs of a change (usageMap: agents, agentsKnown, agentsPartial) against the ceiling of its size. A
// command's runs add up over all its runs in the change (a second /regent:verify counts against the same
// ceiling) — the columns of the table add up to the whole cycle. Rows: the cycle commands that ran or launched an
// agent, in cycle order, then the other commands that launched one (no ceiling: "1 run per delegating step").
// The whole cycle counts the cycle commands only. size: S, M or L of tasks.md, anything else = no ceiling.
// partial: some runs were measured by an older usage.sh, so the counts are a lower bound. null: nothing counted.
function budgetInfo(u, size) {
  if (!u || !u.agentsKnown || !Array.isArray(u.agents)) return null;
  const b = BUDGET[size] || null, cyc = ["propose", "apply", "verify", "archive"];
  const name = (c) => String(c || "").replace(/^\/regent:/, "");
  const by = new Map();
  const row = (c) => by.get(c) || by.set(c, { cmd: c, runs: 0, max: b && cyc.includes(c) ? b[c] : null, over: false, list: [] }).get(c);
  for (const r of u.runs || []) if (cyc.includes(name(r.cmd))) row(name(r.cmd));
  for (const a of u.agents) { const x = row(name(a.cmd)); x.runs += a.runs; x.list.push(String(a.agent).replace(/^regent:/, "") + " " + a.runs); }
  const rows = [...by.values()].sort((x, y) => {
    const i = cyc.indexOf(x.cmd), j = cyc.indexOf(y.cmd);
    return (i < 0 ? cyc.length : i) - (j < 0 ? cyc.length : j);
  });
  const total = rows.filter(r => cyc.includes(r.cmd)).reduce((a, r) => a + r.runs, 0);
  const runs = (n) => plural2(n, "agent run");
  const warnings = [];
  for (const r of rows) {
    r.agents = r.list.join(", "); delete r.list;
    r.over = r.max !== null && r.runs > r.max;
    if (r.over) warnings.push(`/regent:${r.cmd}: ${runs(r.runs)}, ceiling ${r.max} for size ${size}`);
  }
  const cycle = b ? b.cycle : null, over = cycle !== null && total > cycle;
  if (over) warnings.push(`Whole cycle: ${runs(total)}, ceiling ${cycle} for size ${size}`);
  return {
    size: b ? size : "", rows, total, cycle, over, warn: warnings.length > 0, warnings, partial: !!u.agentsPartial,
    text: runs(total) + " in the cycle" + (b ? `, ceiling ${cycle} for size ${size}` : "; tasks.md states no size, so no ceiling"),
  };
}

// The chip of a card whose agent runs are over the ceiling (budgetInfo): { text, title, cmds } — cmds the commands
// over theirs (/regent:apply …, "whole cycle" when only the cycle is), the title every warning. From the usage the
// card already has (data.js: the usage records) and the size of tasks.md — the card and the panel model alike.
// null within budget, without a size or without counted runs.
function budgetChip(m) {
  const b = m ? budgetInfo(m.usage, m.size) : null;
  if (!b || !b.warn) return null;
  const cmds = b.rows.filter(r => r.over).map(r => "/regent:" + r.cmd);
  return {
    text: "over budget", cmds: cmds.length ? cmds : ["whole cycle"],
    title: b.warnings.join("; ") + (b.partial ? " (at least: some runs were measured before agent runs were counted)" : "") +
      " — context/sdd.md → Subagent budget; the Usage tab has the table",
  };
}

// ---------- full-text search (the header search over the files of active changes; board-only) ----------
// The term of the header search for file content: trimmed, lower case, "" below SEARCH_MIN characters (one
// letter would match every line). The summary fields of the cards are matched from the first character.
const SEARCH_MIN = 2;
// the characters of a hit's line kept before and after the match
const SEARCH_PRE = 40, SEARCH_POST = 80;
function searchTerm(q) {
  const t = String(q || "").trim().toLowerCase();
  return t.length >= SEARCH_MIN ? t : "";
}
// The lines of a change's files that hold term (searchTerm), case-insensitive also beyond ASCII, one hit per
// line, in the order of files and then of lines; the health lines of active/<dir>.js are searched last (file "",
// label "Health"). files: [[path, body]] of active/<dir>.js; keep(path): only the files the panel shows. n counts
// all hits, hits keeps the first limit: { file, line, label, pre, hit, post } — raw text, the page escapes it;
// a long line is cut to SEARCH_PRE / SEARCH_POST characters around the match, with "…". preflight: the preflight
// lines of active/<dir>.js, searched after the health lines (file "", label "Preflight").
function searchChange(files, health, term, limit, keep, preflight) {
  const out = { n: 0, hits: [] };
  if (!term) return out;
  const re = new RegExp(term.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "iu");
  const src = (Array.isArray(files) ? files : []).filter(([p]) => !keep || keep(p)).map(([p, b]) => [p, b, p])
    .concat(health ? [["", String(health), "Health"]] : [], preflight ? [["", String(preflight), "Preflight"]] : []);
  for (const [file, body, label] of src) {
    if (!re.test(body)) continue;
    String(body).split("\n").forEach((raw, i) => {
      const l = raw.replace(/\r$/, ""), m = re.exec(l);
      if (!m) return;
      out.n++;
      if (out.hits.length >= limit) return;
      const pre = l.slice(0, m.index), post = l.slice(m.index + m[0].length);
      out.hits.push({
        file, line: i + 1, label: file ? file + ":" + (i + 1) : label, hit: m[0],
        pre: pre.length > SEARCH_PRE ? "…" + pre.slice(-SEARCH_PRE) : pre,
        post: post.length > SEARCH_POST ? post.slice(0, SEARCH_POST) + "…" : post,
      });
    });
  }
  return out;
}

// ---------- insights (the Insights tab; board-only) ----------
// Aggregates over the summaries of data.js only — never the files of a change: the archived changes (closed and
// abandoned) and, where their runs already happened, the active ones. Usage is per machine and an estimate at API
// prices. A Regent version is compared with the one before it only for a size where both have at least INSIGHT_MIN
// closed changes; below that it gets its rows and no comparison.
const INSIGHT_MIN = 5;
// a closed change costing more than OUTLIER_X × the median of its size is listed by name, when the size has at
// least OUTLIER_MIN closed changes with a cost
const OUTLIER_X = 2, OUTLIER_MIN = 3;
// the series of the throughput chart, in a fixed order (the colors follow the kind, never the rank)
const INSIGHT_KINDS = ["feature", "bugfix", "refactor", "other", "abandoned"];
const CYCLE_CMDS = ["propose", "apply", "verify", "archive"];
const INSIGHT_SIZES = ["S", "M", "L", "?"];
const ABANDONED_RE = /Abandoned|Rejected/i;

// n, median and p90 (nearest rank) of the finite numbers in values; null without any.
function quant(values) {
  const v = values.filter(x => typeof x === "number" && isFinite(x)).sort((a, b) => a - b);
  if (!v.length) return { n: 0, median: null, p90: null };
  const n = v.length, mid = n >> 1;
  return { n, median: n % 2 ? v[mid] : (v[mid - 1] + v[mid]) / 2, p90: v[Math.ceil(0.9 * n) - 1] };
}
// "1.10.0" after "1.9.2"; a label that is no plain version sorts after all versions, by text.
function semverCmp(a, b) {
  const p = (x) => (/^\d+(\.\d+)*$/.test(x) ? x.split(".").map(Number) : null), x = p(a), y = p(b);
  if (!x || !y) return x ? -1 : y ? 1 : String(a).localeCompare(String(b));
  for (let i = 0; i < Math.max(x.length, y.length); i++) if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) - (y[i] || 0);
  return 0;
}
// The usage of an archived change: usage.md (the summary fields), else what the transcripts of this machine hold
// (live: usageMap). { cost, active (null: not recorded, the shared usage.md), regent, cmds, live } or null.
function archUsage(a, live) {
  if (a.cost !== "" && a.cost !== undefined && !isNaN(+a.cost)) {
    return { cost: +a.cost, active: a.active === "" || a.active === undefined ? null : +a.active, regent: a.regent || "", cmds: Array.isArray(a.cmdcost) ? a.cmdcost : [], live: false };
  }
  const u = live && live[a.name];
  if (!u) return null;
  return { cost: u.total.cost, active: u.total.active, regent: u.total.regent || "", cmds: u.cmds || [], live: true };
}
function monthLabel(ym) {
  const m = String(ym).match(/^(\d{4})-(\d{2})$/);
  return m ? ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][+m[2] - 1] + " " + m[1] : String(ym);
}

// arch: the "archive" summaries of data.js; active: the cards (cardModel) of the active changes; live: usageMap.
function insights(arch, active, live) {
  arch = Array.isArray(arch) ? arch : []; active = Array.isArray(active) ? active : [];
  const kind = (a) => (ABANDONED_RE.test(a.status || "") ? "abandoned" : /^(feature|bugfix|refactor)$/.test(a.type || "") ? a.type : "other");
  const day = (s) => (/^\d{4}-\d{2}-\d{2}$/.test(String(s || "")) ? s : "");
  const sizeOf = (a) => (/^[SML]$/.test(a.size || "") ? a.size : "?");
  const ver = (r) => (!r || r === "?" ? "unknown" : r);
  const closed = arch.filter(a => kind(a) !== "abandoned");
  const rows = closed.map(a => {
    const u = archUsage(a, live), c = day(a.created), x = day(a.archived);
    return { a, name: a.name, kind: kind(a), size: sizeOf(a), lead: c && x ? days(c, x) : null, u };
  });

  // throughput: closed and abandoned changes per month of the archive date, every month from the first to the last
  const by = {}, undated = arch.filter(a => !day(a.archived)).length;
  for (const a of arch) { const x = day(a.archived); if (x) { const m = x.slice(0, 7); (by[m] = by[m] || {})[kind(a)] = (by[m][kind(a)] || 0) + 1; } }
  const ms = Object.keys(by).sort(), months = [];
  if (ms.length) {
    let [y, m] = ms[0].split("-").map(Number);
    const [ly, lm] = ms[ms.length - 1].split("-").map(Number);
    while (y < ly || (y === ly && m <= lm)) {
      const k = y + "-" + String(m).padStart(2, "0"), counts = by[k] || {};
      months.push({ month: k, counts, total: Object.values(counts).reduce((s, n) => s + n, 0) });
      if (++m > 12) { m = 1; y++; }
    }
  }
  const kinds = INSIGHT_KINDS.filter(k => months.some(r => r.counts[k]));

  // lead time: Created → the archive date, closed changes only
  const group = (list, key, order, val) => order.map(k => Object.assign({ key: k }, quant(list.filter(r => key(r) === k).map(val)))).filter(g => g.n);
  const timed = rows.filter(r => r.lead !== null);
  const lead = {
    all: quant(timed.map(r => r.lead)), missing: rows.length - timed.length,
    bySize: group(timed, r => r.size, INSIGHT_SIZES, r => r.lead),
    byType: group(timed, r => r.kind, INSIGHT_KINDS, r => r.lead),
  };

  // cost and active time per size; outliers by name
  const paid = rows.filter(r => r.u);
  const bySize = INSIGHT_SIZES.map(k => {
    const l = paid.filter(r => r.size === k);
    return { key: k, cost: quant(l.map(r => r.u.cost)), active: quant(l.map(r => r.u.active)), total: l.reduce((s, r) => s + r.u.cost, 0), n: l.length };
  }).filter(g => g.n);
  const outliers = [];
  for (const g of bySize) {
    if (g.cost.n < OUTLIER_MIN || !(g.cost.median > 0)) continue;
    for (const r of paid) if (r.size === g.key && r.u.cost > OUTLIER_X * g.cost.median) outliers.push({ name: r.name, size: r.size, cost: r.u.cost, active: r.u.active, x: r.u.cost / g.cost.median });
  }
  outliers.sort((a, b) => b.x - a.x || a.name.localeCompare(b.name));
  const cost = { bySize, outliers, measured: paid.length, live: paid.filter(r => r.u.live).length, unmeasured: rows.length - paid.length };

  // by Regent version and size; a version is compared with the previous one that has enough changes of the size
  const vrows = [];
  for (const size of INSIGHT_SIZES) {
    const l = paid.filter(r => r.size === size), vs = [...new Set(l.map(r => ver(r.u.regent)))].sort(semverCmp);
    let prev = null;
    for (const v of vs) {
      const m = l.filter(r => ver(r.u.regent) === v);
      const row = { ver: v, size, n: m.length, cost: quant(m.map(r => r.u.cost)).median, active: quant(m.map(r => r.u.active)).median, lead: quant(m.map(r => r.lead)).median, cmp: null };
      const plain = /^\d+(\.\d+)*$/.test(v);
      if (plain && row.n >= INSIGHT_MIN) {
        const pct = (a, b) => (a === null || b === null || !b ? null : Math.round((100 * (a - b)) / b));
        if (prev) row.cmp = { vs: prev.ver, cost: pct(row.cost, prev.cost), active: pct(row.active, prev.active), lead: pct(row.lead, prev.lead) };
        prev = row;
      }
      vrows.push(row);
    }
  }
  const versions = { rows: vrows, compared: vrows.some(r => r.cmp), min: INSIGHT_MIN };

  // verification: closed changes and active ones with a verification run
  const vpool = closed.filter(a => +a.vruns > 0).map(a => ({ vruns: +a.vruns, vfail: a.vfail || [], verdict: a.verdict || "", cmds: (archUsage(a, live) || {}).cmds || null }))
    .concat(active.filter(m => m.vruns > 0).map(m => ({ vruns: m.vruns, vfail: m.vfail || [], verdict: m.verdict || "", cmds: m.usage ? m.usage.cmds || null : null })));
  const stages = new Map();
  for (const v of vpool) {
    const seen = new Set();
    for (const [, n, name] of v.vfail) {
      const s = stages.get(n) || stages.set(n, { n, name, changes: 0, fails: 0 }).get(n);
      s.fails++; if (name) s.name = name;
      if (!seen.has(n)) { seen.add(n); s.changes++; }
    }
  }
  const passed = vpool.filter(v => v.verdict === "PASS");
  const vcmd = vpool.filter(v => v.cmds && v.cmds.length).map(v => v.cmds.filter(c => c[0] === "verify").reduce((s, c) => s + (+c[1] || 0), 0));
  // first pass: one run, it passed and no stage of it failed
  const first = vpool.filter(v => v.vruns === 1 && v.verdict === "PASS" && !v.vfail.length).length;
  const verify = {
    n: vpool.length, firstPass: first, rate: vpool.length ? first / vpool.length : null,
    passed: passed.length, runsToPass: passed.length ? passed.reduce((s, v) => s + v.vruns, 0) / passed.length : null,
    stages: [...stages.values()].sort((a, b) => b.changes - a.changes || b.fails - a.fails || a.n - b.n),
    verifyCmd: { n: vcmd.length, mean: vcmd.length ? vcmd.reduce((s, n) => s + n, 0) / vcmd.length : null },
  };

  // abandoned: the share of the archive and the reason of each
  const ab = arch.filter(a => kind(a) === "abandoned").map(a => ({ name: a.name, archived: a.archived || "", why: a.why || "", done: +a.done || 0, total: +a.total || 0 }))
    .sort((a, b) => (a.archived < b.archived ? 1 : a.archived > b.archived ? -1 : 0));
  const abandoned = { n: ab.length, share: arch.length ? ab.length / arch.length : null, list: ab };

  // cost by command: every change with a measurement, archived and active
  const sum = {}, other = new Set();
  let counted = 0;
  const add = (cmds) => {
    if (!cmds || !cmds.length) return;
    counted++;
    for (const [c, runs, cst] of cmds) {
      const k = CYCLE_CMDS.includes(c) ? c : "other";
      if (k === "other") other.add(c);
      const x = sum[k] = sum[k] || { cmd: k, runs: 0, cost: 0 };
      x.runs += +runs || 0; x.cost += +cst || 0;
    }
  };
  for (const a of arch) { const u = archUsage(a, live); if (u) add(u.cmds); }
  for (const m of active) if (m.usage) add(m.usage.cmds);
  const parts = CYCLE_CMDS.concat("other").filter(k => sum[k]).map(k => sum[k]);
  const ctotal = parts.reduce((s, p) => s + p.cost, 0);
  for (const p of parts) p.share = ctotal > 0 ? p.cost / ctotal : 0;
  const commands = { parts, total: ctotal, changes: counted, other: [...other].sort() };

  return {
    counts: { archived: arch.length, closed: closed.length, abandoned: ab.length, active: active.length },
    throughput: { months, kinds, undated, max: Math.max(0, ...months.map(r => r.total)) },
    lead, cost, versions, verify, abandoned, commands,
  };
}

// ---------- inline SVG of the Insights tab (strings, no DOM; colors come from classes the page styles) ----------
// Stacked columns per month: rows of insights().throughput.months, kinds in INSIGHT_KINDS order (class "k-<kind>"),
// a 2px gap between segments, the total over each column, a native tooltip (<title>) per segment.
function svgStack(months, kinds) {
  const H = 150, top = 16, base = 124, colW = 28, gap = 10, left = 6;
  const max = Math.max(1, ...months.map(r => r.total));
  const W = left * 2 + months.length * (colW + gap);
  let out = `<svg class="ichart" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}" role="img" aria-label="Changes closed per month by type">`;
  out += `<line class="axis" x1="0" y1="${base}" x2="${W}" y2="${base}"/>`;
  months.forEach((r, i) => {
    const x = left + i * (colW + gap);
    let y = base;
    for (const k of kinds) {
      const n = r.counts[k] || 0;
      if (!n) continue;
      const h = Math.max(2, ((base - top) * n) / max);
      const hh = Math.max(1, h - 2);
      out += `<rect class="k-${esc(k)}" x="${x}" y="${(y - h).toFixed(1)}" width="${colW}" height="${hh.toFixed(1)}" rx="2"><title>${esc(monthLabel(r.month) + ": " + k + " " + n)}</title></rect>`;
      y -= h;
    }
    if (r.total) out += `<text class="val" x="${x + colW / 2}" y="${(y - 4).toFixed(1)}" text-anchor="middle">${r.total}</text>`;
    const m = String(r.month).slice(5);
    out += `<text class="lbl" x="${x + colW / 2}" y="${base + 13}" text-anchor="middle">${esc(monthLabel(r.month).slice(0, 3))}</text>`;
    if (i === 0 || m === "01") out += `<text class="lbl" x="${x + colW / 2}" y="${base + 25}" text-anchor="middle">${esc(String(r.month).slice(0, 4))}</text>`;
  });
  return out + "</svg>";
}
// One row of a range chart: a bar to the p90 and a mark at the median, on a scale to max (viewBox 0..100).
function svgRangeBar(median, p90, max, label) {
  const sc = (v) => (max > 0 && v !== null && v !== undefined ? Math.max(0, Math.min(100, (100 * v) / max)) : 0);
  const p = sc(p90), m = sc(median);
  return `<svg class="irange" viewBox="0 0 100 10" preserveAspectRatio="none" role="img" aria-label="${esc(label || "")}">` +
    `<rect class="track" x="0" y="3" width="100" height="4" rx="2"/>` +
    (p90 !== null && p90 !== undefined ? `<rect class="p90" x="0" y="3" width="${p.toFixed(1)}" height="4" rx="2"/>` : "") +
    (median !== null && median !== undefined ? `<rect class="med" x="${Math.max(0, m - 0.8).toFixed(1)}" y="0" width="1.6" height="10"/>` : "") + "</svg>";
}
// A 100% bar of parts [{ cmd, cost, share }], class "c-<cmd>", a gap between segments, a tooltip per segment.
function svgShare(parts) {
  let x = 0, out = '<svg class="ishare" viewBox="0 0 100 8" preserveAspectRatio="none" role="img" aria-label="Cost share by command">';
  const shown = parts.filter(p => p.share > 0);
  shown.forEach((p, i) => {
    const w = 100 * p.share, ww = Math.max(0.3, w - (i < shown.length - 1 ? 0.6 : 0));
    out += `<rect class="c-${esc(p.cmd)}" x="${x.toFixed(2)}" y="0" width="${ww.toFixed(2)}" height="8"><title>${esc(p.cmd + ": " + Math.round(100 * p.share) + "%")}</title></rect>`;
    x += w;
  });
  return out + "</svg>";
}

// ---------- specs ----------
// The requirements index of data.js (`sdd-check.sh index`: "domain: REQ-NNN title (AC: n)" per line) per domain,
// in the order of the index: [{ dom, req, ac, reqs: [{ id, title, ac }] }].
function specIndex(txt) {
  const by = {};
  for (const l of String(txt || "").split("\n")) {
    const m = l.match(/^([^:\s]+): ((?:REQ|INV)-\d+) (.*)\(AC: (\d+)\)\s*$/);
    if (!m) continue;
    const d = by[m[1]] || (by[m[1]] = { dom: m[1], req: 0, ac: 0, reqs: [] });
    d.req++; d.ac += +m[4]; d.reqs.push({ id: m[2], title: m[3].trim(), ac: +m[4] });
  }
  return Object.values(by);
}
// The domains of the Specs tab: those of the index and every main spec with a file on the board (ssigs of data.js:
// a spec without a requirement is in no index line), by name.
function specDomains(index, ssigs) {
  const list = specIndex(index), seen = {};
  for (const d of list) seen[d.dom] = 1;
  for (const dom of Object.keys(ssigs || {})) if (!seen[dom]) list.push({ dom, req: 0, ac: 0, reqs: [] });
  return list.sort((a, b) => a.dom.localeCompare(b.dom));
}
// What a change did to a requirement: the letters of the "reqs" summary field (CHANGE_AWK) — a REQ heading under
// ADDED, MODIFIED or REMOVED of a delta, a task of tasks.md that names it — and, after a ":", the domains of the
// deltas that name it ("at:auth", "m:auth,billing"; a board built before the domains has the letters only).
const REQ_KINDS = [["a", "added"], ["m", "modified"], ["r", "removed"], ["t", "tasks"]];
function reqKinds(v) { const l = String(v || "").split(":")[0]; return REQ_KINDS.filter(([k]) => l.includes(k)).map(([, w]) => w); }
function reqDomains(v) { const s = String(v || ""), i = s.indexOf(":"); return i < 0 ? [] : s.slice(i + 1).split(",").filter(Boolean); }
// The "reqs" field from the files of a change ([[path, text]], in the order of active/<dir>.js) — the same reading
// as CHANGE_AWK: the REQ numbers of the task lines of tasks.md (outside a fenced block) and the REQ headings under
// ADDED, MODIFIED and REMOVED of each delta (specs/<domain>.md; fenced blocks and comments skipped). For the test
// that keeps the two parsers equal.
function reqsOf(files) {
  const rq = {}, add = (r, k, dom) => {
    const [l, d] = (rq[r] || ":").split(":");
    const ds = d ? d.split(",") : [];
    if (dom && !ds.includes(dom)) ds.push(dom);
    rq[r] = (l.includes(k) ? l : l + k) + ":" + ds.join(",");
  };
  for (const [p, body] of files || []) {
    const lines = String(body || "").split("\n").map(l => l.replace(/\r$/, ""));
    let fence = false;
    if (p === "tasks.md") {
      for (const l of lines) {
        if (/^[ \t]*(```|~~~)/.test(l)) { fence = !fence; continue; }
        if (fence || !/^[ \t]*- \[.?\]/.test(l)) continue;
        for (const m of l.match(/REQ-[0-9]+/g) || []) add(m, "t");
      }
    }
    const dm = p.match(/^specs\/([^/]+)\.md$/);
    if (!dm) continue;
    let sec = "", incom = false, hold = "";
    for (const l of lines) {
      if (/^[ \t]*(```|~~~)/.test(l)) { fence = !fence; continue; }
      if (fence) continue;
      // the line without comments, as uncomment() of CHANGE_AWK: the text before a comment joins the text after it
      let o = hold, s = l, skip = false; hold = "";
      for (;;) {
        if (incom) { const i = s.indexOf("-->"); if (i < 0) { hold = o; skip = true; break; } s = s.slice(i + 3); incom = false; }
        const i = s.indexOf("<!--"); if (i < 0) break;
        o += s.slice(0, i); s = s.slice(i + 4); incom = true;
      }
      if (skip) continue;
      const u = o + s;
      if (/^## /.test(u)) { const t = u.slice(3).trim().toUpperCase(); sec = /^ADDED/.test(t) ? "a" : /^MODIFIED/.test(t) ? "m" : /^REMOVED/.test(t) ? "r" : ""; continue; }
      const h = sec && u.match(/^### (REQ-[0-9]+)/);
      if (h) add(h[1], sec, dm[1]);
    }
  }
  for (const r of Object.keys(rq)) rq[r] = rq[r].replace(/:$/, "");
  return rq;
}
// The requirements the active changes ADD that no main spec holds yet, per domain of their delta: { domain: [{ id,
// changes: [{ name, key }] }] }, by REQ number. index: the requirements index of data.js (sdd-check.sh index). A
// board built before the domains of the "reqs" field shows none.
function pendingReqs(changes, index) {
  const have = {}, by = {};
  for (const d of specIndex(index || "")) for (const r of d.reqs) have[d.dom + "/" + r.id] = 1;
  for (const c of changes || []) {
    for (const [id, v] of Object.entries(c.reqs || {})) {
      if (!reqKinds(v).includes("added")) continue;
      for (const dom of reqDomains(v)) {
        if (have[dom + "/" + id]) continue;
        const list = by[dom] || (by[dom] = []);
        let r = list.find(x => x.id === id);
        if (!r) list.push((r = { id, changes: [] }));
        r.changes.push({ name: c.name, key: "active/" + c.dir });
      }
    }
  }
  for (const dom of Object.keys(by)) by[dom].sort((a, b) => (+a.id.slice(4)) - (+b.id.slice(4)));
  return by;
}
// The requirements a delta spec of a change holds, by number: { "REQ-001": { title, ac, body } } — read with parseSpec,
// the parser of the main specs (a delta has the same ### REQ-NNN: Name headings and AC list). files: the files of the
// change ([[path, text]], active/<dir>.js); dom: the delta's domain (specs/<dom>.md). A change without that delta: {}.
function deltaReqs(files, dom) {
  const f = (files || []).find(x => x[0] === "specs/" + dom + ".md"), out = {};
  if (f) for (const r of parseSpec(f[1]).reqs) if (!(r.id in out)) out[r.id] = { title: r.title, ac: r.acs.length, body: r.body };
  return out;
}
// Per REQ the changes that touched it, from the summaries of data.js: { "REQ-001": [{ name, key, place, archived,
// kinds }] } — active changes first, then archived ones, newest first.
function reqChanges(changes, archive) {
  const by = {};
  const add = (c, place) => {
    for (const [id, k] of Object.entries(c.reqs || {})) {
      (by[id] = by[id] || []).push({ name: c.name, key: place + "/" + c.dir, place, archived: c.archived || "", kinds: reqKinds(k) });
    }
  };
  for (const c of changes || []) add(c, "active");
  for (const a of (archive || []).slice().sort((x, y) => (x.dir < y.dir ? 1 : x.dir > y.dir ? -1 : 0))) add(a, "archive");
  return by;
}
// A row of a History table: the retrospective finding /regent:archive appends to its Description ("Retro: …",
// "FINDING: …"; NO FINDINGS is none), and the ABANDONED mark of an abandoned change.
function historyFinding(desc) {
  const d = String(desc || "").trim();
  const abandoned = /^\**ABANDONED\b/.test(d);
  const m = d.match(/(?<=^|[\s(])(?:Retro(?:spective)?|FINDING)\s*:\s*/i);
  if (!m) return { text: d, finding: "", abandoned };
  let text = d.slice(0, m.index).trim(), finding = d.slice(m.index + m[0].length).trim();
  if (text.endsWith("(")) { text = text.slice(0, -1).trim(); finding = finding.replace(/\)$/, "").trim(); }
  text = text.replace(/\s*[—–-]$/, "").replace(/\s*\+$/, "").trim();
  return { text, finding: /^NO FINDINGS?\b/i.test(finding) ? "" : finding, abandoned };
}
// A main spec (ai/specs/<domain>.md): its requirements — id, title, the block under the heading as markdown, the AC
// list — and the rows of its History table, oldest first as written. Comments and fenced code are skipped.
function parseSpec(src) {
  const sm = stripCommentsMap(String(src || "")), L = sm.text.replace(/\r/g, "").split("\n");
  const reqs = [], history = [];
  let cur = null, hist = false, cols = null, fence = false;
  for (let i = 0; i < L.length; i++) {
    const l = L[i];
    if (/^\s*(```|~~~)/.test(l)) fence = !fence;
    if (!fence) {
      const h = l.match(/^(#{1,6})\s+(.*)$/);
      if (h) {
        const r = h[1].length === 3 && h[2].match(/^((?:REQ|INV)-\d+)\s*:?\s*(.*)$/);
        // line: of its heading in the spec file (the editor link of the Specs tab)
        if (r) { cur = { id: r[1], title: r[2].trim(), body: [], acs: [], line: sm.map[i] }; reqs.push(cur); continue; }
        if (h[1].length <= 3) {
          cur = null;
          if (h[1].length === 2) { hist = /^(History|Historia)\b/i.test(h[2].trim()); cols = null; }
          continue;
        }
      }
      if (hist && /^\s*\|/.test(l)) {
        const c = cells(l);
        if (c.every(x => /^:?-{2,}:?$/.test(x))) continue;
        if (!cols) {
          const at = (re) => c.findIndex(x => re.test(x.replace(/[*`]/g, "")));
          cols = { date: at(/^(Date|Data)$/i), change: at(/^(Change|Zmiana)$/i), type: at(/^(Type|Typ)$/i), desc: at(/^(Description|Opis)$/i) };
          if (cols.date < 0 && cols.change < 0) cols = { date: 0, change: 1, type: 2, desc: 3 }; else continue;
        }
        const v = (i) => (i >= 0 && i < c.length ? c[i] : "");
        history.push(Object.assign({ date: v(cols.date), change: v(cols.change).replace(/[`*]/g, "").trim(), type: v(cols.type) }, historyFinding(v(cols.desc))));
        continue;
      }
    }
    if (!cur) continue;
    cur.body.push(l);
    const a = !fence && l.match(/^\s*[-*]\s+(?:\[.\]\s*)?\**(AC-\d+)\**\s*:?\**\s*(.*)$/);
    if (a) cur.acs.push({ id: a[1], text: a[2].trim() });
  }
  for (const r of reqs) r.body = r.body.join("\n").replace(/(\n\s*-{3,}\s*)+\s*$/, "").trim();
  return { reqs, history };
}

// ---------- changes on other branches ----------
// The ghost cards of the board: ghosts are [branch, dir, status, done, total, worktree] per active change of another
// local branch or worktree (data.js, branches() of scripts/dashboard.sh). A change that is also in this working tree
// — active, or archived under its name — is skipped: the board shows it. One card per change; a change on several
// branches shows the one furthest on (most tasks done) and counts the others. By name.
function ghostCards(ghosts, changes, archive) {
  const here = {};
  for (const c of changes || []) here[c.dir] = 1;
  for (const a of archive || []) { here[a.name] = 1; here[a.dir] = 1; }
  const by = {};
  for (const g of ghosts || []) {
    const [branch, dir, status, done, total, worktree] = g;
    if (!dir || here[dir]) continue;
    (by[dir] = by[dir] || []).push({ branch: branch || "", status: status || "", done: +done || 0, total: +total || 0, worktree: worktree || "" });
  }
  return Object.keys(by).sort((a, b) => a.localeCompare(b)).map(dir => {
    const list = by[dir].sort((a, b) => b.done - a.done || b.total - a.total || a.branch.localeCompare(b.branch));
    return Object.assign({ name: dir, others: list.slice(1).map(x => x.branch) }, list[0]);
  });
}

// ---------- the stage table ----------
// One row per stage of "Where am I?" in /regent:status (skills/status/SKILL.md, Step 3.7), in its order, then the
// states only the board has (stage ""). col: a column of COLUMNS or "done"; kind + flag: the label on the card
// (kind "" = no label); cmd: the /regent: command of the next step. stageOf() returns only what a row holds.
// scripts/framework-lint.sh reads the lines between the two markers and compares them with the status skill and
// with the table in docs/dashboard.md — a difference fails `make check`. One row per line, values in double quotes.
// stage-table:begin
const COLUMNS = [
  { id: "propose", label: "Propose", note: "Spec before code" },
  { id: "ready",   label: "Approved", note: "Ready for TDD" },
  { id: "apply",   label: "Apply", note: "Red, green, refactor" },
  { id: "verify",  label: "Verify", note: "Nine-stage check" },
  { id: "close",   label: "Close", note: "Merge the delta, then archive" },
];
const CYCLE = [...COLUMNS, { id: "done", label: "Archived" }];
const STAGES = [
  { id: "incomplete", stage: "change incomplete",                           col: "propose", kind: "warn",  flag: "incomplete",                    cmd: "propose" },
  { id: "hotfix",     stage: "hotfix follow-up, the proper fix is pending", col: "propose", kind: "you",   flag: "hotfix follow-up",              cmd: "bugfix" },
  { id: "draft",      stage: "proposal awaits acceptance",                  col: "propose", kind: "you",   flag: "awaits your approval",          cmd: "propose" },
  { id: "rejected",   stage: "rejected at the proposal stage",              col: "propose", kind: "bad",   flag: "rejected",                      cmd: "archive" },
  { id: "ready",      stage: "ready for implementation",                    col: "ready",   kind: "",      flag: "",                              cmd: "apply" },
  { id: "apply",      stage: "implementation in progress",                  col: "apply",   kind: "",      flag: "",                              cmd: "apply" },
  { id: "unverified", stage: "implemented, unverified",                     col: "verify",  kind: "you",   flag: "unverified",                    cmd: "verify" },
  { id: "failed",     stage: "verification failed",                         col: "verify",  kind: "bad",   flag: "verification FAIL",             cmd: "verify" },
  { id: "close",      stage: "ready to close",                              col: "close",   kind: "ok",    flag: "verified",                      cmd: "archive" },
  { id: "drift",      stage: "",                                            col: "close",   kind: "warn",  flag: "code moved after verification", cmd: "archive" },
  { id: "status",     stage: "",                                            col: "propose", kind: "warn",  flag: "Status: <value>",               cmd: "propose" },
  { id: "abandoned",  stage: "",                                            col: "done",    kind: "muted", flag: "abandoned",                     cmd: "" },
  { id: "archived",   stage: "",                                            col: "done",    kind: "",      flag: "",                              cmd: "" },
];
// stage-table:end

// The row of STAGES a change is at, as the fields of its card: column, flag [kind, text] or null, next command.
// The order of the checks is the order of the signals in /regent:status Step 3.7. It reads fields only (both
// models set them): place, status, origin, total, done, todo, hasProposal, hasVerification, verdict, drift.
function stageOf(m) {
  const at = (id, flag, args) => {
    const s = STAGES.find(x => x.id === id);
    return { stage: id, col: s.col, flag: s.kind ? [s.kind, flag || s.flag] : null, next: s.cmd ? `/regent:${s.cmd} ${m.name}${args || ""}` : "" };
  };
  if (m.place === "archive") return at(/Abandoned|Rejected/i.test(m.status) ? "abandoned" : "archived");
  if (!m.hasProposal) return at("incomplete");
  // a stub /regent:hotfix left (Origin: hotfix …) belongs to /regent:bugfix, not to /regent:propose
  if (m.status === "Draft") return at(/^hotfix(\s|$)/.test(m.origin || "") ? "hotfix" : "draft");
  if (m.status === "Rejected") return at("rejected", "", " --abandon");
  if (m.status !== "Approved") return at("status", "Status: " + (m.status || "none"));
  if (m.total === 0 || m.done === 0) return at("ready");
  if (m.done < m.total) return at("apply", "", m.todo ? " --tasks " + String(+m.todo.slice(2)) : "");
  if (!m.hasVerification) return at("unverified");
  if (m.verdict !== "PASS") return at("failed", "verification " + (m.verdict || "?"));
  return at(m.drift ? "drift" : "close");
}

// ---------- markdown (escapes first, then a small subset) ----------
// Code spans become placeholders first, so **bold** and *em* may wrap code and nothing inside code is formatted.
// A long code span gets break points after / _ - . : = , so a path or a key can wrap in a narrow table column.
function inline(s) {
  const codes = [];
  let t = esc(String(s).replace(/`([^`]+)`/g, (_, c) => "\u0000" + (codes.push(c) - 1) + "\u0000"));
  t = t.replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noopener noreferrer">$1</a>');
  t = t.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, "$1");
  t = t.replace(/\*\*(?!\s)([^*]+?)\*\*/g, "<strong>$1</strong>");
  t = t.replace(/(^|[^*\w])\*([^*\s][^*]*?)\*(?!\w)/g, "$1<em>$2</em>");
  t = t.replace(/\b((?:REQ|INV)-\d+(?:\/AC-\d+)?|T-\d+)\b/g, '<span class="ref">$1</span>');
  return t.replace(/\u0000(\d+)\u0000/g, (_, i) => {
    const c = esc(codes[+i]);
    return "<code>" + (codes[+i].length > 18 ? c.replace(/([/_.:=,-])/g, "$1<wbr>") : c) + "</code>";
  });
}
// Table cells: a "|" inside a code span or escaped as "\|" is content, not a column break.
function cells(l) {
  const t = l.trim().replace(/^\|/, "").replace(/\|$/, "");
  const out = []; let cur = "", code = 0;
  for (let i = 0; i < t.length; i++) {
    const ch = t[i];
    if (ch === "\\" && t[i + 1] === "|") { cur += "|"; i++; continue; }
    if (ch === "`") { let n = 1; while (t[i + n] === "`") n++; code = code === n ? 0 : code || n; cur += t.slice(i, i + n); i += n - 1; continue; }
    if (ch === "|" && !code) { out.push(cur.trim()); cur = ""; continue; }
    cur += ch;
  }
  out.push(cur.trim());
  return out;
}
// The block of a rendered file that holds source line n: lines are the data-line values of the tagged blocks in
// document order (md with a first line); the index of the last block with the greatest line ≤ n — the innermost one
// (a paragraph in a quote) — or -1 when none starts at or before n.
function blockAt(lines, n) {
  let best = -1;
  lines.forEach((l, i) => { if (l <= n && (best < 0 || l >= lines[best])) best = i; });
  return best;
}
// Markdown to HTML. first: the source line of the first line of src — then every block (heading, paragraph, list
// item, table and its rows, code block, quote) carries data-line="<its first source line>", so a search hit can
// scroll to the block that holds its line (blockAt); a comment that spans lines keeps the numbers right. Without it
// no attribute. A function: the source line of line i (from 0) of src (a quote, rendered inside its file).
// commit: optional hash => HTML of a link (or ""): the hash of a "Commit HEAD: <hash>" field line becomes that link;
// without it, or when it gives "", the hash stays text. Code blocks and code spans never reach it.
function md(src, first, commit) {
  const sm = stripCommentsMap(String(src || "")), map = sm.map;
  const L = sm.text.replace(/\r/g, "").split("\n");
  const ln = typeof first === "function" ? (i) => first(map[i] - 1) : first ? (i) => first - 1 + map[i] : null;
  const at = (i) => (ln ? ` data-line="${ln(i)}"` : "");
  const out = []; let para = [], pstart = 0; let i = 0;
  // consecutive "Field: value" lines (Verdict:, Date:, Commit HEAD:) stay one per line instead of running together
  const FIELD = /^\**[\p{Lu}][\p{L} ]{0,28}\**:\**\s/u;
  const flush = () => {
    if (!para.length) return;
    const parts = [[para[0]]];
    for (let k = 1; k < para.length; k++) {
      if (FIELD.test(para[k]) || FIELD.test(para[k - 1])) parts.push([para[k]]); else parts[parts.length - 1].push(para[k]);
    }
    const part = (x) => {
      const t = x.join(" "), h = commit && t.match(/^(\**Commit HEAD:\**\s+)([0-9a-f]{7,40})(?![\w])/i);
      const a = h && commit(h[2]);
      return a ? inline(h[1]) + a + inline(t.slice(h[0].length)) : inline(t);
    };
    out.push(`<p${at(pstart)}>` + parts.map(part).join("<br>") + "</p>"); para = [];
  };
  while (i < L.length) {
    const l = L[i]; let m;
    if ((m = l.match(/^\s*(```|~~~)/))) {
      flush(); const buf = [], s = i; i++;
      while (i < L.length && !L[i].trim().startsWith(m[1])) buf.push(L[i++]);
      i++; out.push(`<pre${at(s)}><code>` + esc(buf.join("\n")) + "</code></pre>"); continue;
    }
    if (/^\s*$/.test(l)) { flush(); i++; continue; }
    if ((m = l.match(/^(#{1,6})\s+(.*)$/))) { flush(); const n = m[1].length; out.push(`<h${n}${at(i)}>${inline(m[2])}</h${n}>`); i++; continue; }
    if (/^\s*(-{3,}|\*{3,}|_{3,})\s*$/.test(l)) { flush(); out.push("<hr>"); i++; continue; }
    if (/^\s*>/.test(l)) {
      flush(); const buf = [], s = i;
      while (i < L.length && /^\s*>/.test(L[i])) buf.push(L[i++].replace(/^\s*>\s?/, ""));
      out.push(`<blockquote${at(s)}>` + md(buf.join("\n"), ln ? (j) => ln(s + j) : undefined, commit) + "</blockquote>"); continue;
    }
    if (/^\s*\|/.test(l) && i + 1 < L.length && /^\s*\|?\s*:?-{2,}/.test(L[i + 1])) {
      flush(); const head = cells(l), s = i; i += 2; const rows = [], rl = [];
      for (;;) {
        while (i < L.length && /^\s*\|/.test(L[i])) { rl.push(i); rows.push(cells(L[i++])); }
        // a blank line inside the table (an entry appended after one) continues it when the next row has the
        // same columns and is not the header of a new table
        let j = i; while (j < L.length && !L[j].trim()) j++;
        if (j > i && j < L.length && /^\s*\|/.test(L[j]) && cells(L[j]).length === head.length &&
            !(j + 1 < L.length && /^\s*\|?\s*:?-{2,}/.test(L[j + 1]))) { i = j; continue; }
        break;
      }
      const td = (tag, c) => `<${tag}${c.length <= 16 && !/\s/.test(c) ? ' class="nw"' : ""}>` + inline(c) + `</${tag}>`;
      out.push(`<table${at(s)}><thead><tr>` + head.map(h => td("th", h)).join("") + "</tr></thead><tbody>" +
        rows.map((r, k) => `<tr${at(rl[k])}>` + r.map(c => td("td", c)).join("") + "</tr>").join("") + "</tbody></table>");
      continue;
    }
    if (/^\s*([-*+]|\d+[.)])\s+/.test(l)) {
      flush(); const ordered = /^\s*\d/.test(l); const items = [];
      while (i < L.length) {
        const x = L[i]; const lm = x.match(/^(\s*)([-*+]|\d+[.)])\s+(.*)$/);
        if (lm) { items.push({ ind: Math.min(4, Math.floor(lm[1].replace(/\t/g, "  ").length / 2)), mark: lm[2], text: lm[3], at: at(i) }); i++; continue; }
        if (/^\s{2,}\S/.test(x) && items.length) { items[items.length - 1].text += " " + x.trim(); i++; continue; }
        break;
      }
      out.push((ordered ? "<ol>" : "<ul>") + items.map(it => {
        const cb = it.text.match(/^\[(.?)\]\s*(.*)$/);
        if (cb) { const x = /x/i.test(cb[1]); return `<li class="chk${x ? " x" : ""}"${it.at} style="--ind:${it.ind}"><span class="cb">${x ? "✓" : ""}</span>${inline(cb[2])}</li>`; }
        const num = ordered ? `<span class="num">${esc(it.mark)}</span>` : "";
        return `<li${it.at} style="--ind:${it.ind}">${num}${inline(it.text)}</li>`;
      }).join("") + (ordered ? "</ol>" : "</ul>"));
      continue;
    }
    if (!para.length) pstart = i;
    para.push(l.trim()); i++;
  }
  flush();
  return out.join("\n");
}

// ---------- what waits on the user ----------
// What waits on the user, in the words of the action to take.
const WAITS = { you: 1, bad: 1, warn: 1 };
function reason(m) {
  const f = m.flag ? m.flag[1] : "";
  if (f === "hotfix follow-up") return ["you", "Finish the hotfix", "root cause, regression test and artifacts are pending"];
  if (f === "awaits your approval") return ["you", "Review the proposal", "and approve it or ask for changes"];
  if (f === "unverified") return ["you", "Run verification", "all tasks are done"];
  if (f === "rejected") return ["bad", "Rejected", "archive it as abandoned or rework the proposal"];
  if (/^verification/.test(f)) return ["bad", "Verification failed", "fix the findings in verification.md"];
  if (f === "code moved after verification") return ["warn", "Code changed after verification", "verify again before archiving"];
  if (f === "incomplete") return ["warn", "No proposal yet", "finish or delete the change"];
  return ["warn", f, ""];
}
function waits(m) { return !!(m.flag && WAITS[m.flag[0]]); }
function layerText(m) {
  return m.layers.length > 1 ? m.layers.map(([k, done, total]) => `${k} ${done}/${total}`).join(", ") : "";
}

// ---------- links to the editor and to the tickets (data.js: root, editor, tickets) ----------
// The editors a file opens in (REGENT_BOARD_EDITOR of dashboard.sh — keep the two lists the same): the address of
// an absolute path p (a "/" path, or "C:/…" on Windows) at line l, and the name the link shows.
const EDITORS = {
  vscode: ["VS Code", (p, l) => "vscode://file" + urlPath(p) + (l ? ":" + l : "")],
  cursor: ["Cursor", (p, l) => "cursor://file" + urlPath(p) + (l ? ":" + l : "")],
  idea: ["IntelliJ IDEA", (p, l) => "idea://open?file=" + encodeURIComponent(p) + (l ? "&line=" + l : "")],
  phpstorm: ["PhpStorm", (p, l) => "phpstorm://open?file=" + encodeURIComponent(p) + (l ? "&line=" + l : "")],
  webstorm: ["WebStorm", (p, l) => "webstorm://open?file=" + encodeURIComponent(p) + (l ? "&line=" + l : "")],
};
// A path as the path of a URL: every segment encoded, a Windows drive kept, always from "/".
function urlPath(p) {
  const s = String(p).split("/").map(x => (/^[A-Za-z]:$/.test(x) ? x : encodeURIComponent(x))).join("/");
  return s.startsWith("/") ? s : "/" + s;
}
// The link of file rel (relative to the project root) in the editor: { href, label }, or null — no root (a snapshot),
// no file, or an editor that is not in EDITORS ("none").
function editorLink(editor, root, rel, line) {
  const e = Object.prototype.hasOwnProperty.call(EDITORS, editor) ? EDITORS[editor] : null;
  if (!e || !root || !rel) return null;
  return { href: e[1](String(root).replace(/\/+$/, "") + "/" + rel, line), label: e[0] };
}
// The address of ticket id from the pattern of REGENT_BOARD_TICKET_URL (http or https, {id} for the key); "" when
// there is no pattern or the key is not one (letters, digits, - _ . # only — never a scheme or a path).
function ticketHref(pattern, id) {
  if (!pattern || !id || !/^https?:\/\/\S*\{id\}/.test(pattern) || !/^[A-Za-z0-9][\w.#-]*$/.test(id)) return "";
  return pattern.split("{id}").join(encodeURIComponent(id));
}
// The address of commit sha from the "commiturl" of data.js (REGENT_BOARD_COMMIT_URL, else derived from the origin
// remote by dashboard.sh: http or https, {sha} for the hash, no credentials); "" when there is no pattern, it holds
// credentials ("user@" before the path) or sha is no hex hash of 7 to 40 characters.
function commitHref(pattern, sha) {
  if (!pattern || !sha || !/^https?:\/\/[^\/@\s]+\/\S*\{sha\}/.test(pattern) || !/^[0-9a-f]{7,40}$/i.test(sha)) return "";
  return pattern.split("{sha}").join(String(sha).toLowerCase());
}

// ---------- the home page across projects (templates/dashboard-index.html) ----------
// The order of "Your move": what failed first, then what waits on you, then the warnings — as on the board.
const MOVE_RANK = { bad: 0, you: 1, warn: 2 };
// One project from the data of its board (d: what data.js passes to window.regentBoard), with the board's own
// logic: the active changes per column of COLUMNS, what waits on the user (a "Your move" row per change: key,
// name, kind, what to do, how, the command), the tasks, the archived changes and the API-equivalent cost on this
// machine — of the active changes and of all of them (the archive: usage.md, else what the hooks measured).
function projectSummary(d) {
  const usage = usageMap(d.usage), sigs = d.sigs || {};
  const cards = (d.changes || []).map(c => cardModel(Object.assign({}, c, { sig: sigs[c.dir] || "" }), usage[c.name]));
  const cols = {};
  for (const c of COLUMNS) cols[c.id] = 0;
  for (const m of cards) if (m.col in cols) cols[m.col]++;
  const moves = cards.filter(waits).sort((a, b) => MOVE_RANK[a.flag[0]] - MOVE_RANK[b.flag[0]] || a.name.localeCompare(b.name))
    .map(m => { const [kind, what, how] = reason(m); return { key: m.key, name: m.name, kind, what, how, next: m.next }; });
  const arch = d.archive || [];
  const active = cards.reduce((a, m) => a + (m.usage ? m.usage.total.cost : 0), 0);
  const past = arch.reduce((a, x) => { const u = archUsage(x, usage); return a + (u && u.cost > 0 ? u.cost : 0); }, 0);
  return {
    project: d.project || "", branch: d.branch || "", generated: d.generated || "", cols, active: cards.length,
    done: cards.reduce((a, m) => a + m.done, 0), total: cards.reduce((a, m) => a + m.total, 0),
    archived: arch.length, moves, cost: { active, all: active + past },
  };
}

// ---------- autopilot (data.js "autopilot", only with ai/autopilot.conf — scripts/dashboard.sh autopilot_part; ap.conf: its
// path in a project whose SDD directory is not ai) ----------
// The state of the strip and its parts. Epoch seconds throughout; now: the browser clock of the render; off: minutes
// east of UTC (tests), as fdate.
// The reasons of limits_check (scripts/autopilot/limits.sh) in words.
const AUTOPILOT_REASONS = {
  "limit-hit": "a step hit the usage limit",
  "five-hour": "the account's 5-hour use is past its stop",
  "weekly": "the account's weekly use is past its stop",
  "budget-5h": "the 5-hour budget is spent",
  "budget-week": "the weekly budget is spent",
};
// "HH:MM" on the day of now, else "YYYY-MM-DD HH:MM"; "" for no time.
function autopilotWhen(epoch, now, off) {
  if (!epoch) return "";
  const t = fdate(epoch, off), n = fdate(now, off);
  return t.slice(0, 10) === n.slice(0, 10) ? t.slice(11) : t;
}
// The phase now: window | outside (schedule.outside = reduced) | off — from the bounds of the window the build saw
// (wnext: the current or the next one), so the strip turns over when the window opens without a rebuild.
function autopilotPhase(ap, now) {
  const w = ap.wnext || [0, 0];
  if (w[0] && w[0] <= now && now < w[1]) return "window";
  return ap.outside === "reduced" ? "outside" : "off";
}
// What waits for a person (data.js autopilot.human, from human.tsv and archive.parked — scripts/autopilot/attention.sh):
// { at, qat, idle, items, wait, blocked, review, count } — items of a kind that waits for a person (HUMAN_WAIT) are
// counted; blocked and review are informational. null without the snapshot.
const HUMAN_WAIT = ["needs-human", "failed", "approve", "blocked-unknown", "archive", "archive-conflict"];
const HUMAN_KINDS = { "needs-human": "needs you", failed: "failed", approve: "Draft to approve", "blocked-unknown": "blocked: unknown", archive: "archive parked", blocked: "blocked", review: "in review", "archive-review": "archive MR in review", "archive-conflict": "archive MR conflicts" };
function autopilotHuman(ap) {
  const h = ap && ap.human;
  if (!h || !Array.isArray(h.items)) return null;
  const items = h.items.filter(r => Array.isArray(r) && r.length >= 8).map(([kind, key, step, since, reason, todo, url, title]) => ({ kind, key, step, since, reason, todo, url, title }));
  const wait = items.filter(i => HUMAN_WAIT.includes(i.kind));
  return { at: h.at || 0, qat: h.qat || 0, idle: h.idle === 1, items, wait, blocked: items.filter(i => i.kind === "blocked"), review: items.filter(i => i.kind === "review" || i.kind === "archive-review"), count: wait.length };
}
// { kind, label, detail }: kind stop | human | wait | limits | shadow | work — in the order a tick's gate checks them
// (config, enabled and the kill switch), then what the last live tick left: when it found nothing else to run and
// something waits for a person (human.tsv: idle = 1, a counted row — "Waiting for you · N", not in shadow mode), then
// the window, the limits. Otherwise the detail of the state adds " · N waiting for you".
function autopilotState(ap, now, off) {
  if (!ap.ok) return { kind: "stop", label: "Stopped", detail: (ap.conf || "ai/autopilot.conf") + " has an error" + (ap.error ? ": " + ap.error.replace(/^ERROR /, "") : "") };
  if (ap.stop !== null && ap.stop !== undefined) return { kind: "stop", label: "Stopped", detail: (ap.stop || "the kill switch is set") + " · autopilot.sh resume removes it" };
  if (!ap.enabled) return { kind: "stop", label: "Stopped", detail: "enabled = false in " + (ap.conf || "ai/autopilot.conf") };
  const b = ap.budget, w = ap.wnext || [0, 0], hu = autopilotHuman(ap);
  const lim = b && b.reason && b.reason !== "ok" && (!b.until || b.until > now) ? b : null;
  const limText = lim ? (AUTOPILOT_REASONS[lim.reason] || lim.reason) : "";
  const phaseOff = autopilotPhase(ap, now) === "off";
  const waiting = hu && hu.count ? " · " + hu.count + " waiting for you" : "";
  if (hu && hu.idle && hu.count && ap.mode !== "shadow") {
    const bits = ["nothing else to run"];
    if (phaseOff) { const at = w[0] > now ? autopilotWhen(w[0], now, off) : String(ap.window || "").slice(0, 5); bits.push(at ? "window opens at " + at : "outside schedule.window"); }
    if (lim) bits.push("limits" + (lim.until ? " until " + autopilotWhen(lim.until, now, off) : "") + ": " + limText);
    if (hu.review.length) bits.push(hu.review.length + " in review");
    return { kind: "human", label: "Waiting for you · " + hu.count, detail: bits.join(" · ") };
  }
  if (phaseOff) {
    const at = w[0] > now ? autopilotWhen(w[0], now, off) : String(ap.window || "").slice(0, 5);
    return { kind: "wait", label: "Waiting for the window", detail: (at ? "opens at " + at : "outside schedule.window") +
      (lim && lim.until > w[0] ? "; then limits until " + autopilotWhen(lim.until, now, off) + ": " + limText : "") + waiting };
  }
  if (lim) return { kind: "limits", label: lim.until ? "Limits until " + autopilotWhen(lim.until, now, off) : "Limits", detail: limText + waiting };
  const tick = ap.lock ? "a tick is running since " + autopilotWhen(ap.lock[1], now, off) + (ap.lock[0] ? " on " + ap.lock[0] : "") : "";
  if (ap.mode === "shadow") return { kind: "shadow", label: "Shadow", detail: (tick || "each tick logs what it would do and writes nothing else") + waiting };
  return { kind: "work", label: "Working", detail: (tick || "one step per tick while the window is open") + waiting };
}
// A TICK line of ticks.log (`TICK <exit> phase= picked= step= outcome= spent= remaining= foreign=`) → its fields and a
// summary in words; null for any other line.
function autopilotTick(line) {
  const m = String(line || "").match(/^TICK (\d+)((?: \S+=\S*)*)/);
  if (!m) return null;
  const f = { exit: +m[1] };
  for (const kv of m[2].trim().split(" ")) { const i = kv.indexOf("="); if (i > 0) f[kv.slice(0, i)] = kv.slice(i + 1); }
  const did = f.picked && f.picked !== "-" ? `${f.picked} ${f.step && f.step !== "-" ? f.step : ""}`.trim() : "";
  const what = { 0: did ? did + ": " + (f.outcome || "done") : "nothing picked", 2: "error (exit 2)", 3: did + ": " + (f.outcome || "parked"),
    10: "nothing to do", 11: "stopped at the gate", 12: "blocked by limits" }[f.exit] || `exit ${f.exit}`;
  const spent = +f.spent > 0 ? ", spent " + fusd(f.spent) : "";
  return Object.assign(f, { text: what + spent });
}
// The last TICK line of the strip's ticks: { at, tick } or null.
function autopilotLast(ap) {
  const t = ap.ticks || [];
  for (let i = t.length - 1; i >= 0; i--) { const k = autopilotTick(t[i][1]); if (k) return { at: t[i][0], tick: k }; }
  return null;
}
// A meter of the strip: spent against a ceiling → { pct (0–100, for the bar), kind ok | warn (≥ 80 %) | bad (spent) }.
function autopilotMeter(spent, of) {
  const pct = of > 0 ? Math.min(100, Math.round(100 * spent / of)) : (spent > 0 ? 100 : 0);
  return { pct, kind: (of > 0 ? spent >= of - 0.005 : spent > 0) ? "bad" : pct >= 80 ? "warn" : "ok" };
}
// An issue key → the form it takes at the start of a change name (select.sh _change_name): lower case, [a-z0-9-].
function autopilotSlug(key) {
  return String(key || "").toLowerCase().replace(/[^a-z0-9]/g, "-").replace(/-+/g, "-").replace(/^-|-$/g, "");
}
// Whether autopilot works on change name: a worktree of autopilot on this host holds it, or the issue key of a TICK
// line of the strip (picked=) starts it (`<key>-<slug>`; an archive step names the change itself).
function autopilotOn(name, ap) {
  if (!ap || !name) return false;
  if ((ap.wt || []).includes(name)) return true;
  for (const t of ap.ticks || []) {
    const k = autopilotTick(t[1]), s = k && k.picked && k.picked !== "-" ? autopilotSlug(k.picked) : "";
    if (s && (name === s || name.startsWith(s + "-"))) return true;
  }
  return false;
}

// The block of the strip with what waits for a person: a row per counted item (its kind, the issue — a link only for an
// https address —, the title, why, what to do, since when) and, folded, the informational ones (blocked, in review).
// Everything through esc(); the folded part stays open as the page left it (open).
function autopilotYou(hu, now, off, open, dim) {
  const known = (k) => (HUMAN_KINDS[k] ? k : "other");
  const row = (i, todo) => {
    const key = /^https:\/\//.test(i.url || "") ? `<a href="${esc(i.url)}" target="_blank" rel="noopener noreferrer">${esc(i.key)}</a>` : `<code>${esc(i.key)}</code>`;
    const title = i.title && i.title !== "-" ? i.title : "", reason = i.reason && i.reason !== "-" ? i.reason : "";
    return `<li><span class="k ${known(i.kind)}">${esc(HUMAN_KINDS[i.kind] || i.kind)}</span>${key}${title ? `<span class="t">${esc(title)}</span>` : ""}` +
      (reason ? `<span class="why">${esc(reason)}</span>` : "") + (todo && i.todo && i.todo !== "-" ? `<span class="do">To do: ${esc(i.todo)}</span>` : "") +
      (i.since ? `<time>${esc(autopilotWhen(i.since, now, off))}</time>` : "") + "</li>";
  };
  const rest = hu.blocked.concat(hu.review);
  const age = hu.qat || hu.at;
  return `<div class="ap-you${dim ? " dim" : ""}"><h3>Waiting for you<span>${hu.count ? hu.count + (hu.count === 1 ? " item" : " items") : "nothing"}${age ? " · as of " + esc(autopilotWhen(age, now, off)) : ""}</span></h3>` +
    (hu.count ? `<ul>${hu.wait.map(i => row(i, true)).join("")}</ul>` : "") +
    (rest.length ? `<details${open ? " open" : ""} data-apyou><summary>Not waiting for you: ${[hu.blocked.length ? hu.blocked.length + " blocked" : "", hu.review.length ? hu.review.length + " in review" : ""].filter(Boolean).join(", ")}</summary>` +
      `<ul>${rest.map(i => row(i, false)).join("")}</ul></details>` : "") + "</div>";
}
// How long the page says another version wrote the board: data.js "older" is the time a build found a data.js written by
// a plugin before 2.3.0 over its own (scripts/dashboard.sh).
const OLDER_SECS = 86400;
function boardOlder(d, now) { const o = d && Number(d.older); return o > 0 && now - o < OLDER_SECS ? o : 0; }
// The banner of an older plugin writing the board, or "".
function olderNote(d, now, off) {
  const o = boardOlder(d, now);
  return o ? `<div class="notice older" role="status"><h2>An older Regent version writes this board</h2><p>At ${esc(autopilotWhen(o, now, off))} a plugin older than ${esc((d && d.writer) || "this one")} rebuilt it. Update that plugin or close its sessions, and run <code>autopilot.sh schedule install</code> again where a job runs it; this one builds it back on its next hook.</p></div>` : "";
}
// The autopilot strip (data.js "autopilot", only with ai/autopilot.conf; docs/dashboard.md#autopilot): its state, the
// ledger's two meters with the account's snapshot, the last tick and its log (unfolded: logOpen), the shadow plan;
// all text through esc(). now: epoch seconds; off as fdate.
function autopilotStrip(ap, now, logOpen, off, youOpen) {
  const st = autopilotState(ap, now, off), b = ap.budget, s = ap.snap;
  const conf = ap.ok ? [ap.mode === "shadow" ? "mode = shadow" : "", "autonomy = " + ap.autonomy, "window " + ap.window].filter(Boolean).join(", ") : "";
  let meters = "";
  // the account's limits (one plan for every project and session of the account): the snapshot's two windows
  if (s) {
    const age = Math.max(0, now - s.at), old = age > 900;
    const row = (lbl, used, reset, stop, what) => {
      // a window that reset after the read: the snapshot's use belongs to the window before, so it is unknown now
      const passed = reset > 0 && reset <= now;
      const known = !passed && used !== null && used !== undefined, pct = known ? Math.min(100, Math.max(0, used)) : 0;
      const kind = !known ? "ok" : stop > 0 && used >= stop ? "bad" : stop > 0 && used >= 0.8 * stop ? "warn" : "ok";
      // the reset: HH:MM today, else the weekday and HH:MM (a weekly window resets within 7 days)
      const o = off === undefined ? -new Date(reset * 1000).getTimezoneOffset() : off, at = fdate(reset, o);
      const when = at.slice(0, 10) === fdate(now, o).slice(0, 10) ? at.slice(11) : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][new Date((reset + o * 60) * 1000).getUTCDay()] + " " + at.slice(11);
      const val = (known ? (Math.round(used * 10) / 10) + "%" : "?") + (reset > now ? " · resets " + when : passed ? " · reset " + when + " passed" : "");
      return `<div class="ap-m ${kind}${old || passed ? " old" : ""}" title="${esc("The account's " + what + " use from the rate-limit snapshot (~/.cache/regent/limits.json), your own sessions included; autopilot stops at " + stop + "%")}">` +
        `<div class="lbl"><span>${esc(lbl)}</span><b>${esc(val)}</b></div><div class="track">${stop > 0 && stop < 100 ? `<s style="left:${stop}%"></s>` : ""}<i style="width:${pct}%"></i></div></div>`; };
    meters += row("Session limit (5 h)", s.h5, s.h5r, s.h5stop, "five-hour") + row("Weekly limit", s.d7, s.d7r, s.d7stop, "weekly") +
      // the expiring weekly window (limits.weekly_expire), as the snapshot said it: not from a stale one, not past the reset
      (s.d7x && !old && s.d7r > now ? `<p class="ap-acct" title="${esc("limits.weekly_expire = " + s.d7x + ": what is left of the week is spent before its reset, up to " + s.d7stop + "%")}">Expiring weekly window open until ${esc(fdate(s.d7r, off === undefined ? -new Date(s.d7r * 1000).getTimezoneOffset() : off).slice(11, 16))}</p>` : "") +
      `<p class="ap-acct${old ? " old" : ""}">Read ${esc(age < 60 ? "just now" : fdur(age) + " ago")}</p>`;
  } else {
    meters += `<p class="ap-acct old" title="${esc("Regent's status line writes ~/.cache/regent/limits.json from the rate_limits Claude Code passes it (CLI sessions; statusLine must point at the bin/ copy of the enabled plugin), and so does a tick's probe")}">Account use unknown: no rate-limit snapshot yet</p>`;
  }
  // autopilot's own spend (its ticks only, every project of this machine) against its budget, one line under them
  if (b) {
    const m5 = autopilotMeter(b.h5, b.b5), m7 = autopilotMeter(b.d7, b.b7), kind = [m5.kind, m7.kind].includes("bad") ? " bad" : [m5.kind, m7.kind].includes("warn") ? " warn" : "";
    meters += `<p class="ap-spend${kind}" title="${esc("Autopilot's own spend in the ledger (its ticks only, not your sessions), every project of this machine, against budget.five_hour_usd and budget.weekly_usd")}">Autopilot spent ${esc(fusd(b.h5) + " of " + fusd(b.b5))} in 5 h, ${esc(fusd(b.d7) + " of " + fusd(b.b7))} in 7 days</p>`;
  }
  const last = autopilotLast(ap), t = ap.ticks || [];
  const lastHtml = `<div class="ap-last"><p>Last tick${last ? ` <time>${esc(last.at.slice(0, 10) === fdate(now, off).slice(0, 10) ? last.at.slice(11, 16) : last.at.replace("T", " ").slice(0, 16))}</time>` : ""}</p>` +
    `<p class="tk">${last ? esc(last.tick.text) : "No tick of this project in ticks.log yet"}</p>` +
    (t.length ? `<details${logOpen ? " open" : ""} data-aplog><summary>${t.length === 1 ? "The ticks.log line" : `Last ${t.length} ticks.log lines`}</summary><ol class="ap-log">` +
      t.slice().reverse().map(([at, line]) => `<li><time>${esc(at.slice(11, 16))}</time><span>${esc(line)}</span></li>`).join("") + "</ol></details>" : "") + "</div>";
  const hu = autopilotHuman(ap), you = hu && (hu.count || hu.blocked.length || hu.review.length) ? autopilotYou(hu, now, off, youOpen, st.kind === "stop" || ap.mode === "shadow") : "";
  const sh = ap.shadow;
  let plan = "";
  if (sh) {
    const tonight = ap.wnext && sh.to >= ap.wnext[0] && ap.wnext[0] > 0;
    const blocked = (sh.blocked || []).reduce((a, x) => a + x[1], 0);
    const sub = [sh.window && (/^outside /.test(sh.window) ? sh.window : "window " + sh.window), plural2(sh.ticks, "tick"), "est " + fusd(sh.est),
      blocked ? `${blocked} blocked by limits (${sh.blocked.map(x => x[0] + " " + x[1]).join(", ")})` : ""].filter(Boolean).join(", ");
    const steps = (sh.steps || []).length ? sh.steps.map(([k, step, e]) => `<li><code>${esc(k)}</code><span class="s">${esc(step)}</span><span class="e">${esc(fusd(e))}</span></li>`).join("")
      : '<li class="none">No step fitted</li>';
    const next = (sh.next || []).length ? sh.next.map(([k, c, step, note]) => `<li title="${esc(c)}"><code>${esc(k)}</code><span class="s">${esc(step)}</span><span class="e">${esc(note)}</span></li>`).join("")
      : '<li class="none">Nothing left: every issue in the shadow state is delivered or waits for a person</li>';
    // "for tonight": the window is open, or the next one starts today
    const tn = ap.wnext && ap.wnext[0] > 0 && (ap.wnext[0] <= now ? now < ap.wnext[1] : fdate(ap.wnext[0], off).slice(0, 10) === fdate(now, off).slice(0, 10));
    plan = `<div class="ap-plan"><h3>Shadow plan${tn ? " for tonight" : ""}<span>${esc(sub)}</span></h3><div class="ap-cols">` +
      `<div><h4>${tonight ? "Tonight so far, in the order of the ticks" : "The last shadow night, in the order of the ticks"}</h4><ol class="ap-steps">${steps}</ol></div>` +
      `<div><h4>The next shadow ticks would pick</h4><ul class="ap-steps">${next}</ul></div></div></div>`;
  }
  return `<section class="ap ${st.kind}${ap.lock && st.kind !== "stop" ? " run" : ""}" aria-label="Autopilot"><span class="ap-node" aria-hidden="true"></span>` +
    `<div class="ap-state"><h2>Autopilot<span class="lbl">${esc(st.label)}</span></h2><p>${esc(st.detail)}</p>${conf ? `<p class="conf">${esc(conf)}</p>` : ""}</div>` +
    (meters ? `<div class="ap-meters">${meters}</div>` : "") + lastHtml + you + plan + "</section>";
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    esc, meta, dated, days, stripComments, plural2, fk, fdur, fusd, fdate, localTime,
    usageMap, aggModels, usageFromMd,
    LIVE_SECS, liveRun, IDLE_DAYS, idleThreshold, idleDays, idleInfo, ACTIVITY, activity, sortLane, boardTitle, faviconHref,
    parseTasks, parseRuns, currentStages, stageSummary, stageKind, parseDecisions, firstHeading, commitMap,
    sddDir, healthInfo, parseHealth, PREFLIGHT_STAGES, preflightInfo, DRAFT_STAGES, healthChip, staleInfo, overlapInfo, CYCLE_STEPS, cycleTimes, BUDGET, budgetInfo, budgetChip,
    SEARCH_MIN, SEARCH_PRE, SEARCH_POST, searchTerm, searchChange, failedStages,
    INSIGHT_MIN, OUTLIER_X, OUTLIER_MIN, INSIGHT_KINDS, CYCLE_CMDS, quant, semverCmp, archUsage, insights, monthLabel, svgStack, svgRangeBar, svgShare,
    specIndex, specDomains, REQ_KINDS, reqKinds, reqDomains, reqsOf, pendingReqs, deltaReqs, reqChanges, historyFinding, parseSpec, ghostCards,
    COLUMNS, CYCLE, STAGES, layersOf, cardModel, fileState, model, stageOf, inline, cells, md, blockAt, stripCommentsMap,
    WAITS, reason, waits, layerText, MOVE_RANK, projectSummary, EDITORS, urlPath, editorLink, ticketHref, commitHref,
    AUTOPILOT_REASONS, HUMAN_WAIT, HUMAN_KINDS, autopilotHuman, autopilotYou, OLDER_SECS, boardOlder, olderNote, autopilotWhen, autopilotPhase, autopilotState, autopilotTick, autopilotLast, autopilotMeter, autopilotSlug, autopilotOn, autopilotStrip,
  };
}
