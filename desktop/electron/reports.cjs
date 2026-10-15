// Reports: table reports of the workspace's records with the official BISU
// header, grouped (by office, status, form, month, cluster) with counts per
// group and totals. reportData builds the rows; reportHtml lays them out as
// an A4 page (the in-system preview and, printed by Electron, the PDF);
// reportXlsx writes the same report as an Excel workbook. Mixed into Store.
const fs = require("node:fs");
const path = require("node:path");
const JSZip = require("jszip");

const STATUS = { pending: "In review", approved: "Approved", rejected: "Needs revision", archived: "Archived" };
const CHANGE = { open: "To revise", resolved: "Fixed, to check", accepted: "Accepted", waived: "Closed" };
const CLUSTERS = { ADF: "Administration and Finance", AQA: "Academic Affairs and Quality Assurance", RIE: "Research, Innovation and Extension", SAS: "Student Affairs and Services" };
const day = (iso) => (iso ? String(iso).slice(0, 10) : "");
const longDate = (iso) =>
  iso ? new Date(`${day(iso)}T00:00:00`).toLocaleDateString("en-PH", { year: "numeric", month: "long", day: "numeric" }) : "";
const escape = (s) => String(s ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const validDay = (v) => (/^\d{4}-\d{2}-\d{2}$/.test(v || "") && Number.isFinite(Date.parse(v)) ? v : null);

const CATALOG = [
  { id: "register", name: "Document register", description: "Every filed document with its control number, form, status and dates, grouped as you choose, with a count per group.", filters: ["period", "office", "status", "group"], groups: ["office", "status", "template", "month"] },
  { id: "status", name: "Documents by office and status", description: "How many documents each office has in review, approved, needing revision and archived, with cluster subtotals.", filters: ["period", "office"] },
  { id: "retention", name: "Retention review", description: "Documents whose retention review date falls within the period, by office, with days left.", filters: ["period", "office"], defaultPeriod: "next90" },
  { id: "requests", name: "Document requests", description: "Requests between offices: who asked, which office, due dates, and what was delivered.", filters: ["period", "office", "requestStatus"] },
  { id: "changes", name: "Revision requests", description: "Changes requested on documents sent back for revision, and whether they were fixed.", filters: ["period", "office", "changeStatus"] },
  { id: "forms", name: "Form usage", description: "How many documents were filed with each form template, by cluster.", filters: ["period", "office"] },
  { id: "activity", name: "Activity summary", description: "What each person did in the period: documents filed, revisions, reviews, requests.", filters: ["period", "office"] },
];

const reports = {
  reportCatalog() {
    this.manager();
    return CATALOG;
  },

  /** The report's rows and layout. p: { report, from, to, office_id, status, group } */
  reportData(p) {
    const u = this.manager();
    const def = CATALOG.find((r) => r.id === p.report);
    if (!def) throw new Error("Choose a report.");
    // Office administrators report on their own office.
    const officeId = u.role === "super_admin" ? p.office_id || null : u.office_id;
    const office = officeId ? this.one("SELECT * FROM offices WHERE id=?", officeId) : null;
    if (officeId && !office) throw new Error("Choose an office.");
    let from = validDay(p.from);
    let to = validDay(p.to);
    if (def.defaultPeriod === "next90" && !from && !to) {
      from = new Date().toISOString().slice(0, 10);
      to = new Date(Date.now() + 90 * 86400000).toISOString().slice(0, 10);
    }
    if (from && to && from > to) [from, to] = [to, from];
    const inPeriod = (col) => {
      const where = [];
      const args = [];
      if (from) where.push(`substr(${col},1,10) >= ?`) && args.push(from);
      if (to) where.push(`substr(${col},1,10) <= ?`) && args.push(to);
      return { sql: where.length ? ` AND ${where.join(" AND ")}` : "", args };
    };
    const period = from || to ? `${from ? longDate(from) : "the beginning"} to ${to ? longDate(to) : "today"}` : "All dates";
    const base = {
      id: def.id,
      title: def.name,
      office: office ? `${office.code} — ${office.name}` : "All offices",
      officeName: office ? office.name : "Document Control Office",
      period,
      filters: [],
      landscape: false,
      groups: [],
      totals: null,
      generatedAt: new Date().toISOString(),
      preparedBy: u.name,
      preparedRole: u.role === "super_admin" ? "Document Control Officer" : u.role === "admin" ? "Office Administrator" : "Staff",
    };
    const officeFilter = (col) => (officeId ? { sql: ` AND ${col}=?`, args: [officeId] } : { sql: "", args: [] });

    if (def.id === "register") {
      const per = inPeriod("d.created_at");
      const of = officeFilter("d.office_id");
      const status = STATUS[p.status] ? p.status : null;
      const group = def.groups.includes(p.group) ? p.group : "office";
      const rows = this.all(
        `SELECT d.code, d.title, d.status, d.created_at, d.retention_date, o.code office_code, o.name office_name,
                t.name template_name, t.form_code, u.name filer
         FROM documents d JOIN offices o ON o.id=d.office_id JOIN users u ON u.id=d.created_by LEFT JOIN templates t ON t.id=d.template_id
         WHERE 1=1${per.sql}${of.sql}${status ? " AND d.status=?" : ""}
         ORDER BY d.created_at`,
        ...per.args, ...of.args, ...(status ? [status] : []),
      );
      const keyOf = {
        office: (r) => `${r.office_code} — ${r.office_name}`,
        status: (r) => STATUS[r.status],
        template: (r) => (r.template_name ? `${r.template_name} (${r.form_code})` : "General documents (no form)"),
        month: (r) => new Date(`${day(r.created_at)}T00:00:00`).toLocaleDateString("en-PH", { year: "numeric", month: "long" }),
      }[group];
      base.landscape = true;
      base.filters.push(`Status: ${status ? STATUS[status] : "All"}`, `Grouped by ${{ office: "office", status: "status", template: "form", month: "month filed" }[group]}`);
      base.columns = [
        { key: "n", label: "No.", align: "right", width: 5 },
        { key: "code", label: "Control No.", width: 13 },
        { key: "title", label: "Document title", width: 30 },
        { key: "form", label: "Form", width: 16 },
        ...(group === "office" ? [] : [{ key: "office", label: "Office", width: 8 }]),
        { key: "status", label: "Status", width: 11 },
        { key: "filer", label: "Filed by", width: 14 },
        { key: "filed", label: "Date filed", width: 10 },
        { key: "retention", label: "Retention review", width: 11 },
      ];
      base.groups = groupRows(rows, keyOf, (r, n) => ({
        n,
        code: r.code,
        title: r.title,
        form: r.form_code || "—",
        office: r.office_code,
        status: STATUS[r.status],
        filer: r.filer,
        filed: day(r.created_at),
        retention: day(r.retention_date),
      }));
      for (const g of base.groups) g.subtotal = { label: `Subtotal: ${g.label}`, values: { title: `${g.rows.length} document${g.rows.length === 1 ? "" : "s"}` } };
      base.totals = { label: "Total documents", values: { title: `${rows.length} document${rows.length === 1 ? "" : "s"}` } };
      base.count = rows.length;
    }

    if (def.id === "status") {
      const per = inPeriod("d.created_at");
      const of = officeFilter("o.id");
      const rows = this.all(
        `SELECT o.code, o.name, o.cluster,
           SUM(d.status='pending') pending, SUM(d.status='approved') approved, SUM(d.status='rejected') rejected,
           SUM(d.status='archived') archived, COUNT(d.id) total
         FROM offices o LEFT JOIN documents d ON d.office_id=o.id${per.sql.replace(/^ AND/, " AND")}
         WHERE 1=1${of.sql}
         GROUP BY o.id ORDER BY o.cluster, o.code`,
        ...per.args, ...of.args,
      );
      const used = rows.filter((r) => r.total > 0 || officeId);
      base.columns = [
        { key: "office", label: "Office", width: 40 },
        { key: "pending", label: "In review", align: "right", width: 12 },
        { key: "approved", label: "Approved", align: "right", width: 12 },
        { key: "rejected", label: "Needs revision", align: "right", width: 12 },
        { key: "archived", label: "Archived", align: "right", width: 12 },
        { key: "total", label: "Total", align: "right", width: 12, strong: true },
      ];
      const sum = (list) => Object.fromEntries(["pending", "approved", "rejected", "archived", "total"].map((k) => [k, list.reduce((n, r) => n + (r[k] || 0), 0)]));
      base.groups = groupRows(used, (r) => `${r.cluster} — ${CLUSTERS[r.cluster] || r.cluster}`, (r) => ({
        office: `${r.code} — ${r.name}`,
        pending: r.pending || 0,
        approved: r.approved || 0,
        rejected: r.rejected || 0,
        archived: r.archived || 0,
        total: r.total || 0,
      }));
      for (const g of base.groups) g.subtotal = { label: `Subtotal: ${g.label.split(" — ")[0]}`, values: sum(g.rows) };
      base.totals = { label: "Total", values: sum(used) };
      base.count = used.length;
      base.filters.push("Documents filed in the period");
    }

    if (def.id === "retention") {
      const per = inPeriod("d.retention_date");
      const of = officeFilter("d.office_id");
      const rows = this.all(
        `SELECT d.code, d.title, d.status, d.retention_date, o.code office_code, o.name office_name
         FROM documents d JOIN offices o ON o.id=d.office_id WHERE 1=1${per.sql}${of.sql} ORDER BY d.retention_date`,
        ...per.args, ...of.args,
      );
      const today = Date.parse(new Date().toISOString().slice(0, 10));
      base.columns = [
        { key: "n", label: "No.", align: "right", width: 6 },
        { key: "code", label: "Control No.", width: 16 },
        { key: "title", label: "Document title", width: 38 },
        { key: "status", label: "Status", width: 14 },
        { key: "retention", label: "Review date", width: 14 },
        { key: "days", label: "Days left", align: "right", width: 12 },
      ];
      base.groups = groupRows(rows, (r) => `${r.office_code} — ${r.office_name}`, (r, n) => {
        const days = Math.round((Date.parse(day(r.retention_date)) - today) / 86400000);
        return { n, code: r.code, title: r.title, status: STATUS[r.status], retention: day(r.retention_date), days: days < 0 ? `${-days} overdue` : String(days) };
      });
      for (const g of base.groups) g.subtotal = { label: `Subtotal: ${g.label}`, values: { title: `${g.rows.length} document${g.rows.length === 1 ? "" : "s"}` } };
      base.totals = { label: "Total for review", values: { title: `${rows.length} document${rows.length === 1 ? "" : "s"}` } };
      base.count = rows.length;
      base.filters.push("Retention review dates in the period");
    }

    if (def.id === "requests") {
      const per = inPeriod("r.created_at");
      const status = ["pending", "fulfilled"].includes(p.requestStatus) ? p.requestStatus : null;
      const rows = this.all(
        `SELECT r.title, r.status, r.created_at, r.due_date, r.fulfilled_at, u.name requester, fo.code from_code, tgt.code to_code, d.code doc_code
         FROM requests r JOIN users u ON u.id=r.created_by LEFT JOIN offices fo ON fo.id=r.requester_office_id
         LEFT JOIN offices tgt ON tgt.id=r.target_office_id LEFT JOIN documents d ON d.id=r.document_id
         WHERE 1=1${per.sql}${officeId ? " AND (r.target_office_id=? OR r.requester_office_id=?)" : ""}${status ? " AND r.status=?" : ""}
         ORDER BY r.created_at`,
        ...per.args, ...(officeId ? [officeId, officeId] : []), ...(status ? [status] : []),
      );
      base.landscape = true;
      base.columns = [
        { key: "n", label: "No.", align: "right", width: 5 },
        { key: "title", label: "Request", width: 30 },
        { key: "from", label: "From", width: 9 },
        { key: "to", label: "To", width: 9 },
        { key: "requester", label: "Requested by", width: 16 },
        { key: "date", label: "Date", width: 10 },
        { key: "due", label: "Due", width: 10 },
        { key: "delivered", label: "Delivered", width: 16 },
      ];
      base.groups = groupRows(rows, (r) => (r.status === "fulfilled" ? "Fulfilled" : "Pending"), (r, n) => ({
        n,
        title: r.title,
        from: r.from_code || "—",
        to: r.to_code || "DCO",
        requester: r.requester,
        date: day(r.created_at),
        due: day(r.due_date) || "—",
        delivered: r.doc_code ? `${r.doc_code} · ${day(r.fulfilled_at)}` : "—",
      }));
      for (const g of base.groups) g.subtotal = { label: `Subtotal: ${g.label}`, values: { title: `${g.rows.length} request${g.rows.length === 1 ? "" : "s"}` } };
      base.totals = { label: "Total requests", values: { title: `${rows.length} request${rows.length === 1 ? "" : "s"}` } };
      base.count = rows.length;
      base.filters.push(`Status: ${status ? (status === "fulfilled" ? "Fulfilled" : "Pending") : "All"}`);
    }

    if (def.id === "changes") {
      const per = inPeriod("i.created_at");
      const of = officeFilter("d.office_id");
      const status = CHANGE[p.changeStatus] ? p.changeStatus : null;
      const rows = this.all(
        `SELECT i.number, i.text, i.location, i.page, i.status, i.created_at, i.resolution, d.code, d.title, o.code office_code, o.name office_name, rr.version fixed_in
         FROM revision_items i JOIN documents d ON d.id=i.document_id JOIN offices o ON o.id=d.office_id
         LEFT JOIN revisions rr ON rr.id=i.resolved_revision_id
         WHERE 1=1${per.sql}${of.sql}${status ? " AND i.status=?" : ""}
         ORDER BY o.code, d.code, i.number`,
        ...per.args, ...of.args, ...(status ? [status] : []),
      );
      base.landscape = true;
      base.columns = [
        { key: "code", label: "Control No.", width: 13 },
        { key: "doc", label: "Document", width: 20 },
        { key: "n", label: "#", align: "right", width: 4 },
        { key: "change", label: "Requested change", width: 32 },
        { key: "where", label: "Where", width: 12 },
        { key: "status", label: "Status", width: 11 },
        { key: "date", label: "Requested", width: 10 },
      ];
      base.groups = groupRows(rows, (r) => `${r.office_code} — ${r.office_name}`, (r) => ({
        code: r.code,
        doc: r.title,
        n: r.number,
        change: r.text + (r.resolution ? ` — Fixed${r.fixed_in ? ` in v${r.fixed_in}` : ""}: ${r.resolution}` : ""),
        where: r.page ? `Page ${r.page}` : r.location || "Whole document",
        status: CHANGE[r.status],
        date: day(r.created_at),
      }));
      const countBy = (list) => {
        const open = list.filter((r) => r.status === "To revise").length;
        return `${list.length} change${list.length === 1 ? "" : "s"}, ${open} still to revise`;
      };
      for (const g of base.groups) g.subtotal = { label: `Subtotal: ${g.label}`, values: { change: countBy(g.rows) } };
      base.totals = { label: "Total", values: { change: countBy(base.groups.flatMap((g) => g.rows)) } };
      base.count = rows.length;
      base.filters.push(`Status: ${status ? CHANGE[status] : "All"}`);
    }

    if (def.id === "forms") {
      const per = inPeriod("d.created_at");
      const rows = this.all(
        `SELECT t.name, t.form_code, t.campus_wide, o.code owner, COUNT(d.id) n
         FROM templates t JOIN offices o ON o.id=t.office_id
         LEFT JOIN documents d ON d.template_id=t.id${per.sql}${officeId ? " AND d.office_id=?" : ""}
         ${officeId ? "WHERE t.campus_wide=1 OR t.office_id=?" : ""}
         GROUP BY t.id ORDER BY t.form_code`,
        ...per.args, ...(officeId ? [officeId, officeId] : []),
      );
      const general = this.one(
        `SELECT COUNT(*) n FROM documents d WHERE d.template_id IS NULL${per.sql}${officeId ? " AND d.office_id=?" : ""}`,
        ...per.args, ...(officeId ? [officeId] : []),
      ).n;
      base.columns = [
        { key: "code", label: "Form code", width: 20 },
        { key: "name", label: "Form", width: 44 },
        { key: "scope", label: "Available to", width: 14 },
        { key: "n", label: "Documents filed", align: "right", width: 14, strong: true },
      ];
      const cluster = (r) => {
        const c = String(r.form_code).split("-")[1];
        return CLUSTERS[c] ? `${c} — ${CLUSTERS[c]}` : "Other forms";
      };
      base.groups = groupRows(rows, cluster, (r) => ({ code: r.form_code, name: r.name, scope: r.campus_wide ? "All offices" : r.owner, n: r.n }));
      if (general) base.groups.push({ label: "No form", rows: [{ code: "—", name: "General documents (filed without a form)", scope: "—", n: general }] });
      for (const g of base.groups) g.subtotal = { label: `Subtotal: ${g.label.split(" — ")[0]}`, values: { n: g.rows.reduce((s, r) => s + r.n, 0) } };
      base.totals = { label: "Total documents", values: { n: base.groups.reduce((s, g) => s + g.subtotal.values.n, 0) } };
      base.count = rows.length;
      base.filters.push("Documents filed in the period");
    }

    if (def.id === "activity") {
      const per = inPeriod("a.created_at");
      const kinds = [
        ["filed", "Filed", ["Document filed"]],
        ["revised", "Revisions", ["Revision added", "Revision changes addressed"]],
        ["reviewed", "Reviews", ["Status changed", "Revision requested", "Document archived", "Document restored"]],
        ["routed", "Sent / received", ["Sent to office", "Document received"]],
        ["requests", "Requests", ["Document requested", "Request fulfilled"]],
        ["other", "Other", []],
      ];
      const rows = this.all(
        `SELECT u.name, o.code office_code, a.action FROM audit a JOIN users u ON u.id=a.actor_id LEFT JOIN offices o ON o.id=u.office_id
         WHERE a.action NOT IN ('Signed in','Signed out')${per.sql}${officeId ? " AND u.office_id=?" : ""}`,
        ...per.args, ...(officeId ? [officeId] : []),
      );
      const people = new Map();
      for (const r of rows) {
        const key = `${r.name}|${r.office_code || "—"}`;
        const rec = people.get(key) || { name: r.name, office: r.office_code || "—", total: 0, ...Object.fromEntries(kinds.map(([k]) => [k, 0])) };
        const kind = kinds.find(([, , actions]) => actions.includes(r.action))?.[0] || "other";
        rec[kind]++;
        rec.total++;
        people.set(key, rec);
      }
      const list = [...people.values()].sort((a, b) => a.office.localeCompare(b.office) || b.total - a.total);
      base.landscape = true;
      base.columns = [
        { key: "name", label: "Name", width: 22 },
        ...kinds.map(([k, label]) => ({ key: k, label, align: "right", width: 10 })),
        { key: "total", label: "Total", align: "right", width: 10, strong: true },
      ];
      const sum = (l) => Object.fromEntries([...kinds.map(([k]) => k), "total"].map((k) => [k, l.reduce((n, r) => n + r[k], 0)]));
      base.groups = groupRows(list, (r) => (r.office === "—" ? "Document Control Office" : r.office), (r) => r);
      for (const g of base.groups) g.subtotal = { label: `Subtotal: ${g.label}`, values: sum(g.rows) };
      base.totals = { label: "Total", values: sum(list) };
      base.count = list.length;
      base.filters.push("Actions recorded in the activity log");
    }
    return base;
  },

  /** The report as an HTML page: in-system preview, and the PDF's source. */
  reportPreview(p) {
    const data = this.reportData(p);
    return { html: reportHtml(data), title: data.title, count: data.count, landscape: data.landscape, filename: reportFilename(data) };
  },

  async reportXlsx(p) {
    const data = this.reportData(p);
    return { buffer: await reportXlsx(data), filename: `${reportFilename(data)}.xlsx` };
  },
};

function groupRows(rows, keyOf, map) {
  const groups = new Map();
  let n = 0;
  for (const r of rows) {
    const k = keyOf(r);
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(r);
  }
  return [...groups.entries()]
    .sort((a, b) => a[0].localeCompare(b[0]))
    .map(([label, list]) => ({ label, rows: list.map((r) => map(r, ++n)) }));
}
const reportFilename = (d) => `${d.title} ${d.office.split(" — ")[0]} ${new Date(d.generatedAt).toISOString().slice(0, 10)}`.replace(/[\\/:*?"<>|]+/g, "-");

let seal = null;
function sealDataUri() {
  if (seal !== null) return seal;
  try {
    seal = `data:image/jpeg;base64,${fs.readFileSync(path.join(__dirname, "assets", "bisu-seal.jpg")).toString("base64")}`;
  } catch {
    seal = "";
  }
  return seal;
}

/** A4 page with the official BISU header (as on BISU's controlled forms). */
function reportHtml(d) {
  const cols = d.columns;
  const cell = (c, v, tag = "td") => `<${tag} class="${c.align === "right" ? "num" : ""}${c.strong ? " strong" : ""}">${escape(v ?? "")}</${tag}>`;
  // A totals label spans the columns before the first total.
  const totalRow = (t, cls) => {
    const first = Math.max(1, cols.findIndex((c, i) => i > 0 && t.values[c.key] !== undefined && t.values[c.key] !== ""));
    return `<tr class="${cls}"><td colspan="${first}" class="label">${escape(t.label)}</td>${cols
      .slice(first)
      .map((c) => cell(c, t.values[c.key] ?? ""))
      .join("")}</tr>`;
  };
  const body = d.groups.length
    ? d.groups
        .map(
          (g) =>
            `<tr class="group"><td colspan="${cols.length}">${escape(g.label)} <span>(${g.rows.length})</span></td></tr>` +
            g.rows.map((r) => `<tr>${cols.map((c) => cell(c, r[c.key])).join("")}</tr>`).join("") +
            (g.subtotal ? totalRow(g.subtotal, "subtotal") : ""),
        )
        .join("")
    : `<tr><td colspan="${cols.length}" class="empty">No records for these filters.</td></tr>`;
  const generated = new Date(d.generatedAt).toLocaleString("en-PH", { dateStyle: "long", timeStyle: "short" });
  return `<!doctype html><html><head><meta charset="utf-8"><title>${escape(d.title)}</title><style>
@page { size: A4 ${d.landscape ? "landscape" : "portrait"}; margin: 14mm 12mm 16mm; }
* { box-sizing: border-box; }
body { font-family: Arial, Helvetica, sans-serif; color: #111; margin: 0; font-size: 10pt; }
.sheet { background: #fff; }
@media screen {
  body { background: #e9e6ef; padding: 18px 0; }
  .sheet { width: ${d.landscape ? 297 : 210}mm; min-height: ${d.landscape ? 210 : 297}mm; margin: 0 auto; padding: 14mm 12mm 16mm; box-shadow: 0 4px 18px rgba(29, 21, 48, 0.18); }
}
.bisu-header { display: grid; grid-template-columns: 78px 1fr 78px; align-items: center; gap: 10px; }
.bisu-header img { width: 74px; height: 74px; object-fit: contain; }
.bisu-header .center { text-align: center; line-height: 1.25; }
.bisu-header .republic { font-size: 10pt; }
.bisu-header .university { font-family: "Times New Roman", Times, serif; font-size: 15pt; font-weight: 700; letter-spacing: .5px; color: #1f0040; }
.bisu-header .campus { font-size: 10pt; }
.bisu-header .office { font-size: 10.5pt; font-weight: 700; margin-top: 2px; }
.bisu-header .values { font-family: "Times New Roman", Times, serif; font-style: italic; font-size: 9.5pt; margin-top: 2px; }
.rule { height: 3px; background: #340167; margin: 8px 0 1px; }
.rule.gold { height: 2px; background: #f8c50b; margin: 0 0 12px; }
h1 { text-align: center; font-size: 13pt; margin: 6px 0 2px; letter-spacing: .4px; text-transform: uppercase; }
.meta { text-align: center; font-size: 9.5pt; margin-bottom: 10px; }
.meta span + span::before { content: "  ·  "; color: #888; }
table { width: 100%; border-collapse: collapse; font-size: 9pt; }
thead { display: table-header-group; }
th { background: #340167; color: #fff; text-align: left; padding: 5px 6px; border: 1px solid #340167; font-weight: 700; }
td { padding: 4px 6px; border: 1px solid #b8b0c8; vertical-align: top; }
tr { page-break-inside: avoid; }
.num { text-align: right; font-variant-numeric: tabular-nums; }
.strong { font-weight: 700; }
tr.group td { background: #ece5f7; font-weight: 700; color: #1f0040; border-color: #b8b0c8; }
tr.group span { font-weight: 400; color: #555; }
tr.subtotal td { background: #faf8fd; font-weight: 700; }
tr.total td { background: #fff5d1; font-weight: 700; border-top: 2px solid #340167; }
td.label { white-space: nowrap; }
td.empty { text-align: center; color: #666; padding: 18px; }
.signatures { display: grid; grid-template-columns: 1fr 1fr; gap: 40px; margin-top: 28px; font-size: 9.5pt; page-break-inside: avoid; }
.signatures .line { border-bottom: 1px solid #111; height: 28px; margin: 4px 0; font-weight: 700; display: flex; align-items: flex-end; }
.footnote { margin-top: 16px; font-size: 8pt; color: #555; }
</style></head><body><div class="sheet">
<header class="bisu-header">
  ${sealDataUri() ? `<img src="${sealDataUri()}" alt="BISU seal">` : "<span></span>"}
  <div class="center">
    <div class="republic">Republic of the Philippines</div>
    <div class="university">BOHOL ISLAND STATE UNIVERSITY</div>
    <div class="campus">Balilihan Campus · Balilihan, Bohol, Philippines</div>
    <div class="office">${escape(/^(office|college)\b|\boffice$/i.test(d.officeName) ? d.officeName : `Office of the ${d.officeName}`)}</div>
    <div class="values">Balance | Integrity | Stewardship | Uprightness</div>
  </div>
  <span></span>
</header>
<div class="rule"></div><div class="rule gold"></div>
<h1>${escape(d.title)}</h1>
<div class="meta"><span>${escape(d.office)}</span><span>${escape(d.period)}</span>${d.filters.map((f) => `<span>${escape(f)}</span>`).join("")}</div>
<table><thead><tr>${cols.map((c) => cell(c, c.label, "th")).join("")}</tr></thead>
<tbody>${body}${d.totals && d.groups.length ? totalRow(d.totals, "total") : ""}</tbody></table>
<div class="signatures">
  <div>Prepared by:<div class="line">${escape(d.preparedBy)}</div>${escape(d.preparedRole)}</div>
  <div>Noted by:<div class="line"></div>Head of Office</div>
</div>
<div class="footnote">Generated by the BISU Document Management System on ${escape(generated)}.</div>
</div></body></html>`;
}

/* ------------------------------ Excel workbook ------------------------------ */

const colName = (n) => {
  let s = "";
  for (n += 1; n > 0; n = Math.floor((n - 1) / 26)) s = String.fromCharCode(65 + ((n - 1) % 26)) + s;
  return s;
};
async function reportXlsx(d) {
  const cols = d.columns;
  const rows = [];
  // style ids: 0 normal, 1 bold, 2 heading row, 3 bordered, 4 group, 5 subtotal, 6 total, 7 title, 8 university, 9 bordered number, 10 italic
  const row = (cells) => rows.push(cells);
  const center = (text, style) => row([[text, style]]);
  center("Republic of the Philippines", 0);
  center("BOHOL ISLAND STATE UNIVERSITY", 8);
  center("Balilihan Campus · Balilihan, Bohol, Philippines", 0);
  center(/^(office|college)\b|\boffice$/i.test(d.officeName) ? d.officeName : `Office of the ${d.officeName}`, 1);
  center("Balance | Integrity | Stewardship | Uprightness", 10);
  row([]);
  center(d.title.toUpperCase(), 7);
  center([d.office, d.period, ...d.filters].join("  ·  "), 0);
  row([]);
  const headerRow = rows.length;
  row(cols.map((c) => [c.label, 2]));
  const value = (c, v) => [v ?? "", c.align === "right" ? 9 : 3];
  for (const g of d.groups) {
    row([[`${g.label} (${g.rows.length})`, 4], ...cols.slice(1).map(() => ["", 4])]);
    for (const r of g.rows) row(cols.map((c) => value(c, r[c.key])));
    if (g.subtotal) row([[g.subtotal.label, 5], ...cols.slice(1).map((c) => [g.subtotal.values[c.key] ?? "", 5])]);
  }
  if (!d.groups.length) row([["No records for these filters.", 3]]);
  if (d.totals && d.groups.length) row([[d.totals.label, 6], ...cols.slice(1).map((c) => [d.totals.values[c.key] ?? "", 6])]);
  row([]);
  row([[`Prepared by: ${d.preparedBy} (${d.preparedRole})`, 0]]);
  row([[`Generated by the BISU Document Management System on ${new Date(d.generatedAt).toLocaleString("en-PH")}`, 10]]);

  const xmlCell = (r, c, [v, s]) => {
    const ref = `${colName(c)}${r + 1}`;
    if (typeof v === "number") return `<c r="${ref}" s="${s}"><v>${v}</v></c>`;
    if (v === "" || v === null) return `<c r="${ref}" s="${s}"/>`;
    return `<c r="${ref}" s="${s}" t="inlineStr"><is><t xml:space="preserve">${escape(v)}</t></is></c>`;
  };
  const last = colName(cols.length - 1);
  const merges = rows
    .map((cells, r) => (cells.length === 1 && r !== headerRow ? `<mergeCell ref="A${r + 1}:${last}${r + 1}"/>` : null))
    .filter(Boolean);
  const sheet = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
<sheetViews><sheetView workbookViewId="0" showGridLines="0"><pane ySplit="${headerRow + 1}" topLeftCell="A${headerRow + 2}" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>
<cols>${cols.map((c, i) => `<col min="${i + 1}" max="${i + 1}" width="${Math.max(8, (c.width || 12) * (d.landscape ? 1.25 : 1.4))}" customWidth="1"/>`).join("")}</cols>
<sheetData>${rows.map((cells, r) => `<row r="${r + 1}">${cells.map((v, c) => xmlCell(r, c, v)).join("")}</row>`).join("")}</sheetData>
${merges.length ? `<mergeCells count="${merges.length}">${merges.join("")}</mergeCells>` : ""}
<pageMargins left="0.5" right="0.5" top="0.6" bottom="0.6" header="0.3" footer="0.3"/>
<pageSetup paperSize="9" orientation="${d.landscape ? "landscape" : "portrait"}" fitToWidth="1" fitToHeight="0"/>
<headerFooter><oddFooter>&amp;L${escape(d.title)}&amp;RPage &amp;P of &amp;N</oddFooter></headerFooter>
</worksheet>`;
  const border = `<border><left style="thin"><color rgb="FFB8B0C8"/></left><right style="thin"><color rgb="FFB8B0C8"/></right><top style="thin"><color rgb="FFB8B0C8"/></top><bottom style="thin"><color rgb="FFB8B0C8"/></bottom><diagonal/></border>`;
  const styles = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<fonts count="6"><font><sz val="10"/><name val="Arial"/></font><font><b/><sz val="10"/><name val="Arial"/></font><font><b/><sz val="10"/><color rgb="FFFFFFFF"/><name val="Arial"/></font><font><b/><sz val="13"/><name val="Arial"/></font><font><b/><sz val="15"/><color rgb="FF1F0040"/><name val="Times New Roman"/></font><font><i/><sz val="9"/><name val="Times New Roman"/></font></fonts>
<fills count="6"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF340167"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFECE5F7"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFFAF8FD"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFFFF5D1"/></patternFill></fill></fills>
<borders count="3"><border><left/><right/><top/><bottom/><diagonal/></border>${border}<border><left style="thin"><color rgb="FFB8B0C8"/></left><right style="thin"><color rgb="FFB8B0C8"/></right><top style="medium"><color rgb="FF340167"/></top><bottom style="thin"><color rgb="FFB8B0C8"/></bottom><diagonal/></border></borders>
<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
<cellXfs count="11">
<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf numFmtId="0" fontId="2" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
<xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="0" fontId="1" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1"/>
<xf numFmtId="0" fontId="1" fillId="4" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1"/>
<xf numFmtId="0" fontId="1" fillId="5" borderId="2" xfId="0" applyFont="1" applyFill="1" applyBorder="1"/>
<xf numFmtId="0" fontId="3" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf numFmtId="0" fontId="4" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="top"/></xf>
<xf numFmtId="0" fontId="5" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="center"/></xf>
</cellXfs></styleSheet>`;
  const zip = new JSZip();
  const R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
  zip.file("[Content_Types].xml", `<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>`);
  zip.file("_rels/.rels", `<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/officeDocument" Target="xl/workbook.xml"/></Relationships>`);
  zip.file("xl/workbook.xml", `<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="${R}"><sheets><sheet name="${escape(d.title.slice(0, 31))}" sheetId="1" r:id="rId1"/></sheets><definedNames><definedName name="_xlnm.Print_Titles" localSheetId="0">'${escape(d.title.slice(0, 31))}'!$${headerRow + 1}:$${headerRow + 1}</definedName></definedNames></workbook>`);
  zip.file("xl/_rels/workbook.xml.rels", `<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="${R}/styles" Target="styles.xml"/></Relationships>`);
  zip.file("xl/worksheets/sheet1.xml", sheet);
  zip.file("xl/styles.xml", styles);
  return zip.generateAsync({ type: "nodebuffer", compression: "DEFLATE" });
}

module.exports = { reports, reportHtml, CATALOG };
