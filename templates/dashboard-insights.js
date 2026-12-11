// dashboard-insights.js — the Insights tab of the board page (templates/dashboard.html): its tables and the words
// around them. Loaded with a plain <script src> after dashboard-lib.js, before the page's own script, and copied
// next to index.html by scripts/dashboard.sh (PAGE_FILES). Called at render time only: it reads the page's state.
"use strict";

// The Insights tab: the aggregation (insights) and the chart geometry (svgStack, svgRangeBar, svgShare) are in
// dashboard-lib.js; here only the tables and the words around them. Summaries only: no file of a change is loaded.
function insightsView(arch) {
  const I = insights(arch, state.models, state.usage);
  if (!I.counts.archived && !I.counts.active) return '<div class="notice"><h2>Nothing to measure yet</h2><p>Insights are built from archived changes. <code>/regent:archive</code> moves a closed change to <code>' + esc(sddDir(state.data.sdd)) + '/changes/archive/</code>.</p></div>';
  const pct = (x) => (x === null || x === undefined ? "—" : Math.round(100 * x) + "%");
  const dd = (x) => (x === null || x === undefined ? "—" : (Math.round(x * 10) / 10) + " d");
  const num = (x) => (x === null || x === undefined ? "—" : String(Math.round(x * 10) / 10));
  const sec = (title, sub, body) => `<section class="iblock"><h2>${esc(title)}${sub ? `<span>${esc(sub)}</span>` : ""}</h2>${body}</section>`;
  const none = (t) => `<p class="note">${esc(t)}</p>`;
  const sizeName = (k) => (k === "?" ? "no size" : "size " + k);
  const cnt = I.counts;
  let h = `<p class="icav">From ${plural2(cnt.archived, "archived change")} (${cnt.closed} closed, ${cnt.abandoned} abandoned) and ${plural2(cnt.active, "active change")}. ` +
    "Cost and active time: <b>estimate, this machine only</b> — measured from the Claude Code transcripts on this machine (or the usage.md an archive kept), tokens × API prices, not a bill.</p>";
  h += '<div class="igrid">';

  // throughput
  const t = I.throughput;
  const legend = (keys, cls) => '<ul class="ileg">' + keys.map(k => `<li><i class="${cls}${esc(k)}"></i>${esc(k)}</li>`).join("") + "</ul>";
  h += sec("Throughput", "changes closed per month, by type", !t.months.length ? none("No archived change has a date prefix yet.") :
    legend(t.kinds, "k-") + `<div class="iscroll">${svgStack(t.months, t.kinds)}</div>` +
    `<details class="fold"><summary>Table</summary><table class="utab"><thead><tr><th>Month</th>${t.kinds.map(k => `<th class="n">${esc(k)}</th>`).join("")}<th class="n">All</th></tr></thead><tbody>` +
    t.months.map(r => `<tr><td>${esc(r.month)}</td>${t.kinds.map(k => `<td class="n">${r.counts[k] || ""}</td>`).join("")}<td class="n">${r.total}</td></tr>`).join("") + "</tbody></table></details>" +
    (t.undated ? none(plural2(t.undated, "archived change") + " without a date prefix are not counted.") : ""));

  // lead time
  const L = I.lead, lmax = Math.max(0, ...L.bySize.concat(L.byType).map(g => g.p90 || 0));
  const ltab = (head, rows, name) => `<table class="utab itab"><thead><tr><th>${head}</th><th class="n">Changes</th><th class="n">Median</th><th class="n">p90</th><th class="bar"></th></tr></thead><tbody>` +
    rows.map(g => `<tr><td>${esc(name(g.key))}</td><td class="n">${g.n}</td><td class="n">${dd(g.median)}</td><td class="n">${dd(g.p90)}</td><td class="bar">${svgRangeBar(g.median, g.p90, lmax, name(g.key) + ": median " + dd(g.median) + ", p90 " + dd(g.p90))}</td></tr>`).join("") + "</tbody></table>";
  h += sec("Lead time", "Created → archived, closed changes", !L.all.n ? none("No closed change has both a Created date and an archive date.") :
    `<p class="ikpi"><b>${dd(L.all.median)}</b> median, <b>${dd(L.all.p90)}</b> p90 over ${plural2(L.all.n, "change")}</p>` +
    ltab("Size", L.bySize, sizeName) + ltab("Type", L.byType, k => k) + '<p class="note">Bar: up to p90; the mark is the median.</p>' +
    (L.missing ? none(plural2(L.missing, "closed change") + " without a Created date are left out.") : ""));

  // cost and active time
  const C = I.cost, cmax = Math.max(0, ...C.bySize.map(g => g.cost.p90 || 0));
  h += sec("Cost and active time", "per size, closed changes", !C.bySize.length ? none("No closed change has a measurement: no usage.md in the archive and no runs in the transcripts of this machine.") :
    `<table class="utab itab"><thead><tr><th>Size</th><th class="n">Changes</th><th class="n">Median cost</th><th class="n">p90 cost</th><th class="bar"></th><th class="n">Median active</th><th class="n">Total</th></tr></thead><tbody>` +
    C.bySize.map(g => `<tr><td>${esc(sizeName(g.key))}</td><td class="n">${g.n}</td><td class="n">${esc(fusd(g.cost.median))}</td><td class="n">${esc(fusd(g.cost.p90))}</td>` +
      `<td class="bar">${svgRangeBar(g.cost.median, g.cost.p90, cmax, sizeName(g.key) + ": median " + fusd(g.cost.median) + ", p90 " + fusd(g.cost.p90))}</td>` +
      `<td class="n">${g.active.n ? esc(fdur(g.active.median)) : "—"}</td><td class="n">${esc(fusd(g.total))}</td></tr>`).join("") + "</tbody></table>" +
    (C.outliers.length ? `<h3>Outliers<span>over ${OUTLIER_X}× the median of their size</span></h3><ul class="checks">` +
      C.outliers.map(o => `<li><span class="pill warn">${esc(o.x.toFixed(1))}×</span><span class="ct"><b>${esc(o.name)}</b> — ${esc(fusd(o.cost))}${o.active !== null ? " in " + esc(fdur(o.active)) : ""}, ${esc(sizeName(o.size))}</span></li>`).join("") + "</ul>" : "") +
    none(`${plural2(C.measured, "closed change")} measured${C.live ? `, ${C.live} of them from the transcripts (no usage.md)` : ""}${C.unmeasured ? `; ${C.unmeasured} without a measurement left out` : ""}. Active time is missing from a shared usage.md.`));

  // by Regent version
  const V = I.versions, sg = (x) => (x === null ? "—" : (x > 0 ? "+" : "") + x + "%");
  h += sec("By Regent version", "closed changes with a measurement", !V.rows.length ? none("No closed change has a measurement.") :
    `<table class="utab"><thead><tr><th>Regent</th><th>Size</th><th class="n">Changes</th><th class="n">Median cost</th><th class="n">Median active</th><th class="n">Median lead</th><th>Against the previous version</th></tr></thead><tbody>` +
    V.rows.map(r => `<tr><td>${esc(r.ver)}</td><td>${esc(r.size)}</td><td class="n">${r.n}</td><td class="n">${esc(fusd(r.cost))}</td><td class="n">${r.active === null ? "—" : esc(fdur(r.active))}</td><td class="n">${dd(r.lead)}</td>` +
      `<td>${r.cmp ? esc(`cost ${sg(r.cmp.cost)}, active ${sg(r.cmp.active)}, lead ${sg(r.cmp.lead)} vs ${r.cmp.vs}`) : `<span class="muted">${r.n < V.min ? "too few to compare" : "—"}</span>`}</td></tr>`).join("") + "</tbody></table>" +
    none(`A version is compared with the previous one only for a size where both have at least ${V.min} closed changes; below that it gets its row and no comparison. A change measured across versions keeps the joined label (1.4.0/1.5.0) and is not compared.`));

  // verification
  const Q = I.verify, top = Q.stages[0];
  h += sec("Verification", "closed changes and active ones with a run", !Q.n ? none("No change has a verification run.") :
    `<div class="ugrid"><div class="ut lead"><b>${pct(Q.rate)}</b><span>First-pass rate (${Q.firstPass} of ${Q.n})</span></div>` +
    `<div class="ut"><b>${num(Q.runsToPass)}</b><span>Average runs to PASS (${plural2(Q.passed, "change")})</span></div>` +
    `<div class="ut"><b>${top ? esc(top.n + ". " + top.name) : "none"}</b><span>Fails most${top ? ` (${plural2(top.changes, "change")})` : ""}</span></div>` +
    (Q.verifyCmd.n ? `<div class="ut"><b>${num(Q.verifyCmd.mean)}</b><span>/regent:verify runs per change, usage (${Q.verifyCmd.n})</span></div>` : "") + "</div>" +
    (Q.stages.length ? `<table class="utab"><thead><tr><th>Stage</th><th class="n">Changes it failed</th><th class="n">Failed runs</th></tr></thead><tbody>` +
      Q.stages.map(s => `<tr><td>${esc(s.n + ". " + s.name)}</td><td class="n">${s.changes}</td><td class="n">${s.fails}</td></tr>`).join("") + "</tbody></table>" : "") +
    none("From the stage tables of verification.md: first pass = one run, PASS, no failed stage. A verification.md rewritten instead of appended to keeps only its last run — the /regent:verify runs from usage show the rest."));

  // abandoned
  const A = I.abandoned;
  h += sec("Abandoned", cnt.archived ? `${pct(A.share)} of the archive` : "", !A.n ? none("No abandoned change.") :
    '<ul class="checks">' + A.list.map(a => `<li><span class="pill muted">${esc(a.archived || "—")}</span><span class="ct"><b>${esc(a.name)}</b>${a.total ? ` — ${a.done} of ${a.total} tasks` : ""}<span class="at">${a.why ? esc(a.why) : "no reason recorded (the ABANDONED row of the History table in " + esc(sddDir(state.data.sdd)) + "/specs/)"}</span></span></li>`).join("") + "</ul>");

  // cost by command
  const K = I.commands;
  h += sec("Cost by command", K.changes ? `${plural2(K.changes, "change")} with a measurement` : "", !K.parts.length ? none("No change has a measurement per command.") :
    legend(K.parts.map(p => p.cmd), "c-") + `<div class="ibar">${svgShare(K.parts)}</div>` +
    `<table class="utab"><thead><tr><th>Command</th><th class="n">Runs</th><th class="n">Cost</th><th class="n">Share</th></tr></thead><tbody>` +
    K.parts.map(p => `<tr><td><code>${esc(p.cmd)}</code></td><td class="n">${p.runs}</td><td class="n">${esc(fusd(p.cost))}</td><td class="n">${pct(p.share)}</td></tr>`).join("") +
    `<tr><td>all</td><td class="n">${K.parts.reduce((s, p) => s + p.runs, 0)}</td><td class="n">${esc(fusd(K.total))}</td><td class="n">100%</td></tr></tbody></table>` +
    (K.other.length ? none("other: " + K.other.join(", ")) : ""));

  return h + "</div>";
}
