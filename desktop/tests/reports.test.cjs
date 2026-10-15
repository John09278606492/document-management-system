// Reports: grouped tables with counts and totals, the official BISU header,
// office scoping for administrators, date filters, and the Excel workbook.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const JSZip = require("jszip");
const { Store } = require("../electron/store.cjs");
const password = "Reports-test-42";

function workspace(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-reports-"));
  const store = new Store(path.join(root, "workspace"));
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.setup({ name: "Ana Reyes", email: "dco@example.test", password });
  store.saveUser({ name: "CCIS admin", email: "ccis@example.test", password, role: "admin", office_id: "CCIS" });
  store.saveUser({ name: "CCIS staff", email: "staff@example.test", password, role: "staff", office_id: "CCIS" });
  const file = path.join(root, "memo.txt");
  fs.writeFileSync(file, "memo");
  const docs = {};
  for (const [title, office] of [["Faculty load", "CCIS"], ["Class schedule", "CCIS"], ["Payroll", "HRM"], ["Leave form", "HRM"], ["Clearance", "REG"]])
    docs[title] = store.createDocument({ title, office_id: office }, file);
  store.setStatus({ id: docs["Payroll"], status: "approved" });
  store.requestRevision({ id: docs["Faculty load"], items: [{ text: "Fix the total units", page: 1, x: 0.1, y: 0.1, w: 0.3, h: 0.05 }] });
  // One document filed long ago, outside "this year".
  store.run("UPDATE documents SET created_at=? WHERE id=?", "2024-03-15T08:00:00.000Z", docs["Clearance"]);
  return { store, docs };
}
const as = (store, email) => {
  store.logout();
  store.login({ email, password });
};

test("document register: grouped by office with subtotals and a total; other groupings", (t) => {
  const { store } = workspace(t);
  const d = store.reportData({ report: "register" });
  assert.deepEqual(d.groups.map((g) => [g.label.split(" — ")[0], g.rows.length]), [["CCIS", 2], ["HRM", 2], ["REG", 1]]);
  assert.deepEqual(d.groups.map((g) => g.subtotal.values.title), ["2 documents", "2 documents", "1 document"]);
  assert.equal(d.totals.values.title, "5 documents");
  assert.deepEqual(d.groups.flatMap((g) => g.rows.map((r) => r.n)), [1, 2, 3, 4, 5]);
  assert.equal(d.landscape, true);
  const byStatus = store.reportData({ report: "register", group: "status" });
  assert.deepEqual(byStatus.groups.map((g) => [g.label, g.rows.length]), [["Approved", 1], ["In review", 3], ["Needs revision", 1]]);
  assert.ok(byStatus.columns.some((c) => c.key === "office"), "office column when not grouped by office");
  // Period and status filters.
  const thisYear = store.reportData({ report: "register", from: "2026-01-01", to: "2026-12-31" });
  assert.equal(thisYear.totals.values.title, "4 documents");
  assert.match(thisYear.period, /January 1, 2026 to December 31, 2026/);
  assert.equal(store.reportData({ report: "register", status: "approved" }).count, 1);
  // Reversed dates are swapped, not rejected.
  assert.equal(store.reportData({ report: "register", from: "2026-12-31", to: "2026-01-01" }).count, 4);
});

test("summary by office and status adds up by cluster and in total", (t) => {
  const { store } = workspace(t);
  const d = store.reportData({ report: "status" });
  const row = (code) => d.groups.flatMap((g) => g.rows).find((r) => r.office.startsWith(`${code} —`));
  assert.deepEqual({ ...row("CCIS") }, { office: row("CCIS").office, pending: 1, approved: 0, rejected: 1, archived: 0, total: 2 });
  assert.deepEqual({ ...row("HRM") }, { office: row("HRM").office, pending: 1, approved: 1, rejected: 0, archived: 0, total: 2 });
  assert.deepEqual({ ...d.totals.values }, { pending: 3, approved: 1, rejected: 1, archived: 0, total: 5 });
  for (const g of d.groups) assert.equal(g.subtotal.values.total, g.rows.reduce((n, r) => n + r.total, 0));
  assert.ok(d.groups.every((g) => /^(ADF|AQA|RIE|SAS) — /.test(g.label)), "grouped by cluster");
});

test("other reports: changes, forms, activity, requests, retention", (t) => {
  const { store, docs } = workspace(t);
  const changes = store.reportData({ report: "changes" });
  assert.equal(changes.count, 1);
  assert.equal(changes.groups[0].rows[0].where, "Page 1");
  assert.match(changes.totals.values.change, /1 change, 1 still to revise/);
  const forms = store.reportData({ report: "forms" });
  assert.equal(forms.totals.values.n, 5, "all documents counted, general ones too");
  const activity = store.reportData({ report: "activity" });
  const all = activity.groups.flatMap((g) => g.rows);
  assert.ok(all.some((r) => r.name === "Ana Reyes" && r.filed === 5 && r.reviewed === 2));
  assert.equal(activity.totals.values.total, all.reduce((n, r) => n + r.total, 0));
  store.createRequest({ title: "Copy of payroll", description: "For audit", target_office_id: "HRM" });
  const requests = store.reportData({ report: "requests" });
  assert.deepEqual(requests.groups.map((g) => [g.label, g.rows.length]), [["Pending", 1]]);
  store.run("UPDATE documents SET retention_date=? WHERE id=?", new Date(Date.now() + 10 * 86400000).toISOString().slice(0, 10), docs["Leave form"]);
  const retention = store.reportData({ report: "retention" });
  assert.equal(retention.count, 1, "next 90 days by default");
  assert.equal(retention.groups[0].rows[0].days, "10");
});

test("office administrators report on their office only; staff cannot", (t) => {
  const { store } = workspace(t);
  as(store, "ccis@example.test");
  const d = store.reportData({ report: "register", office_id: "HRM" });
  assert.equal(d.office, "CCIS — College of Computing and Information Sciences");
  assert.equal(d.count, 2);
  assert.deepEqual(store.reportData({ report: "status" }).groups.flatMap((g) => g.rows).map((r) => r.office.split(" — ")[0]), ["CCIS"]);
  as(store, "staff@example.test");
  assert.throws(() => store.reportData({ report: "register" }), /administrator/);
  assert.throws(() => store.reportCatalog(), /administrator/);
});

test("the report page has the BISU header, table, totals and signatures; Excel matches", async (t) => {
  const { store } = workspace(t);
  as(store, "ccis@example.test");
  const { html, filename, count } = store.reportPreview({ report: "register" });
  for (const text of ["Republic of the Philippines", "BOHOL ISLAND STATE UNIVERSITY", "Balilihan Campus", "College of Computing and Information Sciences", "Balance | Integrity | Stewardship | Uprightness", "DOCUMENT REGISTER", "Total documents", "Prepared by:", "CCIS Admin", "Office Administrator", "Noted by:"])
    assert.ok(html.toUpperCase().includes(text.toUpperCase()), text);
  assert.match(html, /<img src="data:image\/jpeg;base64,/);
  assert.match(html, /@page \{ size: A4 landscape/);
  assert.equal(count, 2);
  assert.match(filename, /^Document register CCIS \d{4}-\d{2}-\d{2}$/);
  const { buffer } = await store.reportXlsx({ report: "register" });
  const zip = await JSZip.loadAsync(buffer);
  const sheet = await zip.file("xl/worksheets/sheet1.xml").async("string");
  assert.match(sheet, /BOHOL ISLAND STATE UNIVERSITY/);
  assert.match(sheet, /DOCUMENT REGISTER/);
  assert.match(sheet, /Control No\./);
  assert.match(sheet, /Total documents/);
  assert.match(sheet, /<mergeCell ref="A2:/);
  assert.ok(await zip.file("xl/styles.xml").async("string"));
});
