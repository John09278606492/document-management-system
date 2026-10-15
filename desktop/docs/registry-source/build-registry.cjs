// Builds electron/official-forms.json — the official BISU document code
// registry — from the BISU Doc Repository pages captured into this folder:
//   sites-pages-*.json  forms (AQA, RIE, SAS), procedures, manuals
//   adf-forms.csv       the "Administration and Finance Forms List" sheet
// Source: https://sites.google.com/bisu.edu.ph/bisu-docs-repo (BISU login).
//   node docs/registry-source/build-registry.cjs
const fs = require("node:fs");
const path = require("node:path");

const here = __dirname;
const out = path.join(here, "../../electron/official-forms.json");
const CODE = /^([A-Z]{1,3})-([A-Z]{2,4})-([A-Z0-9]{2,5})-(\d{1,4})$/;
const KIND = { F: "form", SP: "procedure", M: "manual" };
const MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];

function isoDate(text) {
  const m = /([A-Za-z]+)\.?\s+(\d{1,2}),?\s+(\d{4})/.exec(text || "");
  if (!m) return null;
  const month = MONTHS.findIndex((x) => x.startsWith(m[1].toLowerCase().slice(0, 3)));
  if (month < 0) return null;
  return `${m[3]}-${String(month + 1).padStart(2, "0")}-${m[2].padStart(2, "0")}`;
}
function parseCsv(t) {
  const rows = [];
  let row = [], f = "", q = false;
  for (let i = 0; i < t.length; i++) {
    const c = t[i];
    if (q) {
      if (c === '"' && t[i + 1] === '"') { f += '"'; i++; }
      else if (c === '"') q = false;
      else f += c;
    } else if (c === '"') q = true;
    else if (c === ",") { row.push(f); f = ""; }
    else if (c === "\n") { row.push(f); rows.push(row); row = []; f = ""; }
    else if (c !== "\r") f += c;
  }
  if (f || row.length) { row.push(f); rows.push(row); }
  return rows;
}
const clean = (s) => String(s || "").replace(/\s+/g, " ").trim();

const entries = new Map();
const problems = [];
function add(raw) {
  const code = raw.code.toUpperCase().replace(/\s+/g, "");
  const m = CODE.exec(code);
  if (!m) return problems.push(`skipped malformed code ${raw.code}`);
  const revisions = raw.revisions
    .filter((r) => r.rev !== null && r.rev !== undefined)
    .map((r) => ({ rev: r.rev, date: r.date, obsolete: !!r.obsolete }))
    .sort((a, b) => b.rev - a.rev);
  const current = revisions.find((r) => !r.obsolete) || revisions[0] || null;
  const entry = {
    code,
    name: clean(raw.name),
    kind: KIND[m[1]] || "document",
    cluster: m[2],
    office: m[3],
    section: clean(raw.section) || null,
    revision: current ? current.rev : null,
    effective: current ? current.date : null,
    obsolete: revisions.filter((r) => r !== current).map((r) => r.rev).sort((a, b) => a - b),
  };
  if (!entry.name) problems.push(`${code}: no name`);
  const prev = entries.get(code);
  if (prev) {
    // Same code listed twice: keep the entry with the newer revision.
    problems.push(`${code}: listed twice ("${prev.name}" / "${entry.name}")`);
    if ((prev.revision ?? -1) >= (entry.revision ?? -1)) return;
  }
  entries.set(code, entry);
}

// Repository pages: [CODE] Name, then "Revision N (Month D, YYYY) [- Obsolete]".
for (const file of fs.readdirSync(here).filter((f) => /^sites-pages-.*\.json$/.test(f))) {
  const pages = JSON.parse(fs.readFileSync(path.join(here, file), "utf8"));
  for (const items of Object.values(pages))
    for (const it of items)
      add({
        code: it.code,
        name: it.name,
        section: it.section,
        revisions: it.revs.map((r) => ({ rev: r.rev, date: isoDate(r.date), obsolete: r.obsolete })),
      });
}

// ADF sheet: # | SECTION | PROCESS | CODE | DESCRIPTION | REV 0..6 (OBSOLETE / NEW REVISION).
const rows = parseCsv(fs.readFileSync(path.join(here, "adf-forms.csv"), "utf8"));
let section = "";
for (const r of rows) {
  if (clean(r[0]).startsWith("#")) section = clean(r[0]).replace(/^#\s*/, "");
  const code = clean(r[3]).replace(/\s+/g, "").toUpperCase();
  if (!CODE.test(code)) continue;
  const cols = r.slice(5, 12).map((x) => clean(x).toUpperCase());
  let cur = cols.findIndex((x) => /NEW|CURRENT|ACTIVE/.test(x));
  if (cur < 0) cur = cols.reduce((a, x, i) => (x ? i : a), -1);
  add({
    code,
    name: r[4],
    section: clean(r[2]),
    revisions: cols.map((x, i) => (x ? { rev: i, date: null, obsolete: i !== cur } : null)).filter(Boolean),
  });
}

const list = [...entries.values()].sort((a, b) => a.code.localeCompare(b.code, "en", { numeric: true }));
const registry = {
  source: "BISU Doc Repository (sites.google.com/bisu.edu.ph/bisu-docs-repo)",
  captured: new Date().toISOString().slice(0, 10),
  count: list.length,
  forms: list,
};
fs.writeFileSync(out, JSON.stringify(registry, null, 1) + "\n");

const by = (k) => list.reduce((m, e) => ((m[e[k]] = (m[e[k]] || 0) + 1), m), {});
console.log(`wrote ${list.length} entries to ${path.relative(process.cwd(), out)}`);
console.log("by kind:", by("kind"));
console.log("by cluster:", by("cluster"));
console.log("offices:", Object.keys(by("office")).sort().join(" "));
console.log("without current revision:", list.filter((e) => e.revision === null).map((e) => e.code).join(" ") || "none");
if (problems.length) console.log("notes:\n  " + problems.join("\n  "));
