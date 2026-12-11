// dashboard-specs.js — the Specs tab of the board page (templates/dashboard.html): the main specs of ai/specs/ per
// domain, their requirements and AC, the changes that touched each requirement and the History table with the
// retrospective findings. Loaded with a plain <script src> after dashboard-lib.js, before the page's own script,
// and copied next to index.html by scripts/dashboard.sh (PAGE_FILES). Called at render time only: it reads the
// page's state. The parsing (specDomains, parseSpec, reqChanges, pendingReqs, deltaReqs) is in dashboard-lib.js.
"use strict";

// The index of data.js lists the domains and their requirements; the text of a spec comes from specs/<domain>.js,
// loaded when its domain is shown and again when data.js names a new signature for it (ssigs).
function specsView() {
  const d = state.data, sigs = d.ssigs || {};
  const doms = specDomains(d.index || "", sigs);
  // what the active changes ADD that no main spec holds yet; a domain only they name (a new spec) gets its chip too
  const pend = pendingReqs(d.changes, d.index || "");
  for (const dom of Object.keys(pend)) if (!doms.some(x => x.dom === dom)) doms.push({ dom, req: 0, ac: 0, reqs: [], fresh: true });
  doms.sort((a, b) => a.dom.localeCompare(b.dom));
  if (!doms.length) return '<div class="notice"><h2>No main specs yet</h2><p><code>/regent:archive</code> merges the delta specs of a closed change into <code>' + esc(sddDir(state.data.sdd)) + '/specs/&lt;domain&gt;.md</code>; they show up here.</p></div>';
  const cur = doms.find(x => x.dom === state.spec) || doms[0];
  const reqs = doms.reduce((a, x) => a + x.req, 0), acs = doms.reduce((a, x) => a + x.ac, 0);
  const pendN = Object.values(pend).reduce((a, l) => a + l.length, 0);
  let h = '<div class="arch-bar"><div class="types">' + doms.map(x =>
    `<button type="button" class="${x === cur ? "on" : ""}" data-spec="${esc(x.dom)}"${x.fresh ? ' title="No main spec yet: requirements pending in active changes"' : ""}>${esc(x.dom)}<span class="n">${x.fresh ? "new" : x.req}</span></button>`).join("") +
    `</div><span>${plural2(doms.length, "domain")}, ${plural2(reqs, "requirement")}, ${acs} AC` +
    `${pendN ? ` in the main specs, ${pendN} pending` : ""}</span></div>`;

  const sig = sigs[cur.dom] || "", got = state.specs[cur.dom];
  if (sig && (!got || got.sig !== sig)) loadSpec(cur.dom, sig);
  const sp = got && !got.error ? got.model : null;
  const by = reqChanges(d.changes, d.archive);
  const q = state.q.trim().toLowerCase();
  // the requirements of the spec file once it is loaded, those of the index until then
  const text = sp ? Object.fromEntries(sp.reqs.map(r => [r.id, r])) : {};
  const list = (sp ? sp.reqs.map(r => ({ id: r.id, title: r.title, ac: r.acs.length })) : cur.reqs)
    .filter(r => matches(q, r.id, r.title, text[r.id] ? text[r.id].body : ""));
  const rel = `${sddDir(d.sdd)}/specs/${cur.dom}.md`;
  const pd = pendingDetail(cur.dom, pend[cur.dom] || [], d.changes), pendAC = pd.rows.every(r => pd.by[r.id]) ? pd.rows.reduce((a, r) => a + pd.by[r.id].ac, 0) : -1;
  h += `<section class="spec"><div class="spec-h"><h2>${esc(cur.dom)}</h2><span class="mono">${esc(rel)}</span>` +
    `<span>${cur.fresh ? "no main spec yet" : plural2(cur.req, "requirement") + ", " + cur.ac + " AC"}</span>` +
    (pd.rows.length ? `<span>${cur.fresh ? plural2(pd.rows.length, "requirement") + " pending" : pd.rows.length + " pending"}${pendAC >= 0 ? ` (${pendAC} AC)` : ""}</span>` : "") +
    (got && got.error ? `<span class="err">Could not load specs/${esc(cur.dom)}.js — rerun dashboard.sh.</span>` : !sp && sig ? "<span>Loading…</span>" : "") + "</div>" +
    (cur.fresh ? "" : editLink(rel));

  // a domain with no main spec yet has no requirement to list: its pending ones follow
  if (!list.length) h += cur.fresh && !q ? "" : `<p class="note">${q ? "No requirement of this domain matches the search." : "No requirement in this spec."}</p>`;
  else h += '<ul class="reqs">' + list.map(r => {
    const t = text[r.id], open = !!state.sopen[cur.dom + "/" + r.id], ch = by[r.id] || [];
    const chips = ch.map(c => `<button class="chg ${c.place}" type="button" data-key="${esc(c.key)}" title="${esc((c.place === "active" ? "Active change" : "Archived " + (c.archived || "")) + ": " + (c.kinds.join(", ") || "named"))}">` +
      `${esc(c.name)}<span>${esc(c.kinds.join(", "))}</span></button>`).join("");
    return `<li class="req${open ? " open" : ""}"><button class="req-h" type="button" data-req="${esc(cur.dom + "/" + r.id)}" aria-expanded="${open}">` +
      `<span class="id">${esc(r.id)}</span><b>${esc(r.title)}</b><span class="n">${r.ac} AC</span></button>` +
      (chips ? `<div class="chgs">${chips}</div>` : "") +
      (open ? `<div class="req-b">${t ? editLink(rel, t.line) + '<div class="md">' + md(t.body) + "</div>" : `<p class="note">${sp ? "Not in the spec file." : "Loading…"}</p>`}</div>` : "") + "</li>";
  }).join("") + "</ul>";

  // the requirements active changes ADD to this domain that the main spec does not hold yet (by the delta's domain):
  // number, title and AC from the delta spec of the change (its file loads with the tab). The change is named once in
  // the heading when one change adds them all; a chip per row only when several changes do.
  const pl = pd.rows.filter(r => matches(q, r.id, pd.by[r.id] ? pd.by[r.id].title : "", ...r.changes.map(c => c.name)));
  if (pl.length) {
    const one = pd.names.length === 1 ? pd.rows[0].changes[0] : null;
    h += `<h3>Pending<span>${plural2(pl.length, "requirement")} ` + (one ? `from <button class="lnk" type="button" data-key="${esc(one.key)}" title="Open the change">${esc(one.name)}</button>` : "added by active changes") +
      ", not in the main spec yet</span></h3>" + '<ul class="reqs">' + pl.map(r => {
        const t = pd.by[r.id], k = cur.dom + "/pending/" + r.id, open = !!state.sopen[k];
        const head = t ? `<span class="id">${esc(r.id)}</span><b>${esc(t.title)}</b><span class="n">${t.ac} AC</span>`
          : `<span class="id">${esc(r.id)}</span><b class="dim">${pd.wait ? "Loading…" : "Title not available"}</b>`;
        return `<li class="req pending${open ? " open" : ""}">` +
          (t ? `<button class="req-h" type="button" data-req="${esc(k)}" aria-expanded="${open}">${head}</button>` : `<div class="req-h">${head}</div>`) +
          (one ? "" : '<div class="chgs">' + r.changes.map(c => `<button class="chg active" type="button" data-key="${esc(c.key)}" title="Active change: added">${esc(c.name)}<span>added</span></button>`).join("") + "</div>") +
          (open && t ? `<div class="req-b"><div class="md">${md(t.body)}</div></div>` : "") + "</li>";
      }).join("") + "</ul>";
  }

  if (sp && sp.history.length) {
    // a change of the History table opens its panel when the board knows it (by name, archived or active)
    const keys = {};
    for (const a of d.archive || []) keys[a.name] = "archive/" + a.dir;
    for (const c of d.changes || []) keys[c.name] = "active/" + c.dir;
    const rows = sp.history.filter(x => matches(q, x.date, x.change, x.type, x.text, x.finding));
    const found = sp.history.filter(x => x.finding).length;
    h += `<h3>History<span>${plural2(sp.history.length, "change")}${found ? `, ${plural2(found, "retrospective finding")}` : ""}, as /regent:archive wrote them</span></h3>` +
      '<div class="arch-wrap"><table class="arch hist"><thead><tr><th>Date</th><th>Change</th><th class="hide-s">Type</th><th>Description</th></tr></thead><tbody>' +
      rows.map(x => `<tr><td class="d">${esc(x.date)}</td><td>${keys[x.change] ? `<button class="lnk" type="button" data-key="${esc(keys[x.change])}">${esc(x.change)}</button>` : esc(x.change)}</td>` +
        `<td class="hide-s type">${esc(x.type)}</td><td>${x.abandoned ? '<span class="pill muted">Abandoned</span> ' : ""}${inline(x.text)}` +
        (x.finding ? `<div class="finding"><span class="pill warn">Finding</span>${inline(x.finding)}</div>` : "") + "</td></tr>").join("") +
      "</tbody></table></div>";
  }
  return h + "</section>";
}
// The pending requirements of a domain with what their delta specs say: rows (pendingReqs of the domain), by (REQ number
// -> { title, ac, body } from the first change whose loaded file holds it), names (the changes adding any), wait (a file
// still loading). The files of the changes (active/<dir>.js) load here, like specs/<domain>.js; nothing loads without
// pending requirements.
function pendingDetail(dom, rows, changes) {
  const dd = {}, names = [], out = { rows, by: {}, names, wait: false };
  for (const r of rows) for (const c of r.changes) {
    if (!names.includes(c.name)) names.push(c.name);
    const dir = c.key.slice(7);
    if (!dd[dir]) {
      const card = (changes || []).find(x => x.dir === dir), det = state.active[dir], st = card ? fileState(det, card.sig) : "error";
      if (card && (st === "load" || st === "stale")) loadActive(dir, card.sig);
      if (st === "load") out.wait = true;
      dd[dir] = deltaReqs(det && !det.error ? det.files : null, dom);
    }
    if (!out.by[r.id] && dd[dir][r.id]) out.by[r.id] = dd[dir][r.id];
  }
  return out;
}
function loadSpec(dom, sig) {
  loadScript("specs/" + dom + "@" + sig, "specs/" + encodeURIComponent(dom) + ".js?t=" + encodeURIComponent(sig), () => {
    if (state.swant[dom] !== sig) return;
    state.specs[dom] = { sig, error: true };
    if (state.view === "specs") renderSoon();
  });
  state.swant[dom] = sig;
}
// specs/<domain>.js: like active/<dir>.js it carries no signature of its own — it answers the latest request
window.regentSpec = function (dom, src) {
  state.specs[dom] = { sig: state.swant[dom] || "", model: parseSpec(src) };
  if (state.view === "specs") renderSoon();
};
