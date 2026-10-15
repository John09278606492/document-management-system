// Reading filed documents: official form codes in headers/footers (Word,
// Excel, PDF, scanned images via offline OCR), the official registry, office
// detection, the full-text index, and search scoping.
const { test, after } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { Store } = require("../electron/store.cjs");
const intel = require("../electron/doc-intel.cjs");
const { ftsQuery } = require("../electron/content.cjs");
const { main: makeFixtures } = require("./fixtures/make-form-fixtures.cjs");
const password = "Content-test-42";

const forms = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-forms-"));
const ready = makeFixtures(forms);
const at = (name) => path.join(forms, name);
after(async () => {
  await intel.shutdown();
  fs.rmSync(forms, { recursive: true, force: true });
});

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-content-"));
  const store = new Store(path.join(root, "workspace"));
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.setup({ name: "DCO", email: "dco@example.test", password });
  return { store, root };
}
const asStaff = (store, office) => {
  const email = `${office.toLowerCase()}@example.test`;
  if (!store.one("SELECT id FROM users WHERE email=?", email))
    store.saveUser({ name: `${office} staff`, email, password, role: "staff", office_id: office });
  store.logout();
  store.login({ email, password });
};
const asDco = (store) => {
  store.logout();
  store.login({ email: "dco@example.test", password });
};

test("official registry: lookups, tolerant codes, and revision history", () => {
  const reg = intel.registry();
  assert.ok(reg.forms.length > 600);
  assert.equal(intel.registryEntry("F-AQA-INS-006").name.toLowerCase().includes("faculty"), true);
  // Spacing, dash and OCR look-alike variations resolve to the same entry.
  assert.equal(intel.registryEntry("F - AQA - INS - 06")?.code, "F-AQA-INS-006");
  assert.equal(intel.registryEntry("nonsense"), null);
  const withHistory = reg.forms.find((f) => f.obsolete.length);
  assert.ok(withHistory.revision > Math.max(...withHistory.obsolete));
  assert.equal(new Set(reg.forms.map((f) => f.code)).size, reg.forms.length);
});

test("footers in Word, Excel and PDF files fill in code, revision, office and template", async (t) => {
  await ready;
  const { store } = fixture(t);

  const load = await store.analyzeFile({}, at("Faculty Load.docx"));
  assert.equal(load.method, "docx");
  assert.equal(load.code.code, "F-AQA-INS-006");
  assert.equal(load.code.revision, 2);
  assert.equal(load.code.effective, "2024-07-01");
  assert.equal(load.code.revisionStatus, "current");
  assert.equal(load.code.cluster.code, "AQA");
  assert.equal(load.office.code, "CCIS"); // "College of Computing…" in the body
  assert.equal(load.template, null);

  const old = await store.analyzeFile({}, at("Faculty Load old.docx"));
  assert.equal(old.code.revisionStatus, "obsolete");
  assert.equal(old.code.form.revision, 2);

  // The real HTE Feedback Form prints the wrong cluster (ADF for AQA).
  const hte = await store.analyzeFile({}, at("HTE Feedback.docx"));
  assert.equal(hte.code.code, "F-AQA-INS-016");
  assert.equal(hte.code.match, "corrected");
  assert.match(hte.notes.join(" "), /F-ADF-INS-016.*F-AQA-INS-016/);

  const cash = await store.analyzeFile({}, at("Daily Cash Count.xlsx"));
  assert.equal(cash.method, "xlsx");
  assert.equal(cash.code.code, "F-ADF-FIN-004");
  assert.equal(cash.office.code, "FIN");

  const travel = await store.analyzeFile({}, at("Travel Order.pdf"));
  assert.equal(travel.method, "pdf");
  assert.equal(travel.code.code, "F-ADF-ADM-003");
  assert.equal(travel.office.code, "HRM");

  const letter = await store.analyzeFile({}, at("Plain letter.docx"));
  assert.equal(letter.textFound, true);
  assert.equal(letter.code, null);

  // Once the form is a template, its files select that template. A template
  // needs its blank form, and the file must show the form's code.
  await assert.rejects(() => store.templateWithChecks("adoptOfficialForm", { code: "F-AQA-INS-006" }), /Attach the blank form file of Faculty Load/);
  await assert.rejects(
    () => store.templateWithChecks("adoptOfficialForm", { code: "F-AQA-INS-006" }, at("HTE Feedback.docx")),
    /This file shows F-AQA-INS-016, not F-AQA-INS-006/,
  );
  const tid = await store.templateWithChecks("adoptOfficialForm", { code: "F-AQA-INS-006" }, at("Faculty Load.docx"));
  const template = store.one("SELECT * FROM templates WHERE id=?", tid);
  assert.equal(template.campus_wide, 1);
  assert.equal(template.form_code, "F-AQA-INS-006");
  assert.throws(() => store.adoptOfficialForm({ code: "F-AQA-INS-006" }, at("Faculty Load.docx")), /already a template/);
  assert.throws(() => store.adoptOfficialForm({ code: "F-XXX-YYY-001" }), /official list/);
  assert.equal((await store.analyzeFile({}, at("Faculty Load.docx"))).template.id, tid);
  assert.equal(
    store.officialForms().forms.find((f) => f.code === "F-AQA-INS-006").template.id,
    tid,
  );

  // Office staff always file under their own office and cannot adopt forms.
  asStaff(store, "REG");
  const staffView = await store.analyzeFile({}, at("Faculty Load.docx"));
  assert.equal(staffView.office, null);
  assert.equal(staffView.template.id, tid); // campus-wide
  assert.throws(() => store.adoptOfficialForm({ code: "F-AQA-INS-016" }), /Officer/);
});

test("scanned photos and image-only PDFs are read with offline OCR", async (t) => {
  await ready;
  const { store } = fixture(t);
  for (const name of ["Request slip photo.jpg", "Request slip scan.pdf"]) {
    const a = await store.analyzeFile({}, at(name));
    assert.equal(a.method, "ocr", name);
    assert.equal(a.code?.code, "F-AQA-QAS-022", name);
    assert.equal(a.code.revision, 0, name);
    assert.equal(a.office?.code, "REG", name); // "Office of the University Registrar"
    assert.ok(a.chars > 100, name);
  }
});

test("full-text index: search inside documents, scoped to the user's records", async (t) => {
  await ready;
  const { store } = fixture(t);
  const travel = store.createDocument({ title: "HR travel", office_id: "HRM" }, at("Travel Order.pdf"));
  const slip = store.createDocument({ title: "Slip", office_id: "REG" }, at("Request slip scan.pdf"));
  const load = store.createDocument({ title: "Load", office_id: "CCIS" }, at("Faculty Load old.docx"));
  assert.equal(await store.indexBacklog(), 3);
  assert.equal(await store.indexBacklog(), 0); // nothing left to read

  const status = store.state().contentIndex;
  assert.deepEqual({ ...status }, { total: 3, done: 3, failed: 0, with_text: 3 });

  const travelRow = store.one("SELECT * FROM documents WHERE id=?", travel);
  assert.equal(travelRow.detected_code, "F-ADF-ADM-003");
  assert.equal(travelRow.detected_status, "current");
  const loadRow = store.listDocuments().find((d) => d.id === load);
  assert.equal(loadRow.detected_code, "F-AQA-INS-006");
  assert.equal(loadRow.detected_revision, 1);
  assert.equal(loadRow.detected_status, "obsolete");

  const hits = store.searchContent({ query: "tagbilaran" });
  assert.deepEqual(hits.map((h) => h.document_id), [travel]);
  assert.match(hits[0].snippet, /\u0002Tagbilaran\u0003/);
  // Prefix matching, several words, OCR'd text.
  assert.deepEqual(store.searchContent({ query: "registr offic" }).map((h) => h.document_id), [slip]);
  assert.deepEqual(store.searchContent({ query: "" }), []);
  assert.deepEqual(store.searchContent({ query: "zzzz-not-there" }), []);

  // Other offices never see contents they cannot open; sharing grants it.
  asStaff(store, "CCIS");
  assert.deepEqual(store.searchContent({ query: "tagbilaran" }), []);
  assert.equal(store.state().contentIndex, null);
  asDco(store);
  store.route({ id: travel, office_id: "CCIS" });
  asStaff(store, "CCIS");
  assert.deepEqual(store.searchContent({ query: "tagbilaran" }).map((h) => h.document_id), [travel]);

  // A new revision replaces the indexed text and the detected code.
  asDco(store);
  store.addRevision({ id: load, note: "Current form" }, at("Faculty Load.docx"));
  await store.indexBacklog();
  const updated = store.one("SELECT * FROM documents WHERE id=?", load);
  assert.equal(updated.detected_revision, 2);
  assert.equal(updated.detected_status, "current");
  assert.deepEqual(store.searchContent({ query: "technology department" }).map((h) => h.document_id), [load]);
});

test("permanent deletion removes the document's indexed text", async (t) => {
  await ready;
  const { store } = fixture(t);
  const did = store.createDocument({ title: "Old travel", office_id: "HRM" }, at("Travel Order.pdf"));
  await store.indexBacklog();
  assert.equal(store.searchContent({ query: "tagbilaran" }).length, 1);
  store.setStatus({ id: did, status: "archived" });
  store.run("UPDATE documents SET archived_at=? WHERE id=?", new Date(Date.now() - 6 * 365.25 * 86400000).toISOString(), did);
  store.purgeDocuments({ ids: [did], confirm: "DELETE" });
  assert.equal(store.searchContent({ query: "tagbilaran" }).length, 0);
  assert.equal(store.one("SELECT COUNT(*) n FROM document_text").n, 0);
  assert.equal(store.one("SELECT COUNT(*) n FROM text_index").n, 0);
});

test("search terms become safe FTS prefix queries", () => {
  assert.equal(ftsQuery('Faculty "load" OR -x*'), '"faculty"* "load"* "or"* "x"*');
  assert.equal(ftsQuery("  ...  "), null);
  assert.equal(ftsQuery("Señor café"), '"señor"* "café"*');
});

test("blank form import: a folder of forms is matched to templates by code", async (t) => {
  await ready;
  const { store, root } = fixture(t);
  const dir = path.join(root, "blank forms");
  const put = (sub, name, from) => {
    fs.mkdirSync(path.join(dir, sub), { recursive: true });
    const target = path.join(dir, sub, name);
    if (from) fs.copyFileSync(at(from), target);
    return target;
  };
  put("AQA", "Faculty Load.docx", "Faculty Load.docx");
  put("AQA", "Faculty Load old.docx", "Faculty Load old.docx"); // same code, older
  put("AQA", "HTE Feedback.docx", "HTE Feedback.docx"); // wrong cluster printed
  put("AQA", "Submission log.docx", "Submission log.docx"); // outdated revision
  put("AQA", "Clearance request.docx", "Clearance request.docx"); // new BISU form
  put("AQA", "Faculty Reports Log.docx", "Faculty Reports Log.docx"); // newer revision
  put("ADF", "Daily Cash Count.xlsx", "Daily Cash Count.xlsx");
  put("ADF", "Travel Order.pdf", "Travel Order.pdf");
  put("", "Plain letter.docx", "Plain letter.docx");
  put("SAS", "F-SAS-REG-021 Clients Request Slip.docx", "Plain letter.docx"); // code only in the name
  put("", "Request slip photo.jpg", "Request slip photo.jpg"); // not a blank form document
  fs.writeFileSync(put("AQA", "~$culty Load.docx"), "lock file");
  fs.writeFileSync(put("", "setup.exe"), "not a form");

  // A template from before blank forms were required (no file).
  const cash = store.saveTemplate({ name: "Daily cash count", office_id: "FIN", form_code: "F-ADF-FIN-004", retention_years: 5 }, at("Daily Cash Count.xlsx"));
  store.run("UPDATE templates SET file_id=NULL WHERE id=?", cash);
  const travel = store.saveTemplate({ name: "Travel order", office_id: "HRM", form_code: "F - ADF - ADM - 003", retention_years: 5 }, at("Faculty Load old.docx"));

  const progress = [];
  const rows = await store.scanBlankForms(dir, { onProgress: (p) => progress.push(p) });
  assert.equal(rows.length, 11); // lock file and .exe ignored
  assert.equal(progress.at(-1).done, 11);
  const by = (name) => rows.find((r) => r.name === name);

  assert.deepEqual(
    [by("Faculty Load.docx").action, by("Faculty Load.docx").selected, by("Faculty Load.docx").code],
    ["create", true, "F-AQA-INS-006"],
  );
  assert.equal(by("Faculty Load old.docx").action, "skip");
  assert.match(by("Faculty Load old.docx").reason, /same code/);
  assert.equal(by("HTE Feedback.docx").code, "F-AQA-INS-016");
  assert.deepEqual([by("Daily Cash Count.xlsx").action, by("Daily Cash Count.xlsx").selected], ["attach", true]);
  assert.deepEqual([by("Travel Order.pdf").action, by("Travel Order.pdf").selected], ["replace", false]);
  assert.match(by("Travel Order.pdf").reason, /Faculty Load old\.docx/);
  assert.equal(by("Plain letter.docx").action, "skip");
  assert.match(by("Request slip photo.jpg").reason, /Not a blank form: templates must be Word, Excel or PDF/);
  const named = by("F-SAS-REG-021 Clients Request Slip.docx");
  assert.deepEqual([named.code, named.source, named.action], ["F-SAS-REG-021", "file name", "create"]);
  const outdated = by("Submission log.docx");
  assert.deepEqual([outdated.action, outdated.selected], ["create", false]);
  assert.match(outdated.reason, /Outdated revision: Rev\. 1; the official list has Rev\. 2/);
  // A BISU form that is not in the list yet: named from its title.
  const fresh = by("Clearance request.docx");
  assert.deepEqual([fresh.action, fresh.selected, fresh.newForm, fresh.form], ["create", true, true, "Student Clearance Request"]);
  // A newer revision than the list.
  const newer = by("Faculty Reports Log.docx");
  assert.deepEqual([newer.action, newer.selected, newer.newer], ["create", true, true]);
  assert.match(newer.reason, /the list will be updated to Rev\. 3/);

  // Only the chosen rows are applied; each file is stored with its template.
  const results = store.applyBlankForms(rows.filter((r) => r.selected));
  assert.ok(results.every((r) => r.ok), JSON.stringify(results));
  assert.deepEqual(results.map((r) => r.action).sort(), ["attached", "created", "created", "created", "created", "created"]);
  const loadTemplate = store.templateForCode("F-AQA-INS-006");
  assert.equal(loadTemplate.campus_wide, 1);
  assert.equal(store.one("SELECT original_name FROM files WHERE id=?", loadTemplate.file_id).original_name, "Faculty Load.docx");
  assert.ok(store.one("SELECT file_id FROM templates WHERE id=?", cash).file_id);
  const travelRow = store.one("SELECT t.*, f.original_name FROM templates t JOIN files f ON f.id=t.file_id WHERE t.id=?", travel);
  assert.equal(travelRow.original_name, "Faculty Load old.docx"); // not replaced
  assert.equal(travelRow.office_id, "HRM");
  assert.equal(store.templateForCode("F-AQA-INS-007"), null); // outdated, not chosen
  assert.match(
    store.one("SELECT detail FROM audit WHERE action='Blank forms imported'").detail,
    /5 templates created, 1 forms attached, 0 replaced/,
  );

  // The official list grew and changed from the files themselves.
  const listed = (code) => store.officialForms().forms.find((f) => f.code === code);
  assert.deepEqual(
    (({ name, revision, effective, added, builtIn }) => ({ name, revision, effective, added, builtIn }))(listed("F-AQA-QAS-123")),
    { name: "Student Clearance Request", revision: 0, effective: "2026-10-01", added: true, builtIn: false },
  );
  assert.equal(store.templateForCode("F-AQA-QAS-123").name, "Student Clearance Request");
  const updated = listed("F-AQA-INS-038");
  assert.deepEqual([updated.revision, updated.added, updated.builtIn, updated.obsolete.includes(1)], [3, true, true, true]);
  // Filing a copy of the new form now recognizes it as listed and current.
  const copy = await store.analyzeFile({}, at("Clearance request.docx"));
  assert.deepEqual([copy.code.form.name, copy.code.revisionStatus], ["Student Clearance Request", "current"]);
  // The additions survive reopening the workspace (stored with it).
  intel.setAddedForms([]);
  const reopened = new Store(path.join(root, "workspace"));
  reopened.close();
  assert.equal(intel.registryEntry("F-AQA-QAS-123").name, "Student Clearance Request");

  // Scanning again: attached forms now offer replacement; replacing works.
  const again = await store.scanBlankForms(dir);
  const travelAgain = again.find((r) => r.name === "Travel Order.pdf");
  assert.equal(again.find((r) => r.name === "Faculty Load.docx").action, "replace");
  assert.deepEqual(store.applyBlankForms([travelAgain]).map((r) => r.action), ["replaced"]);
  const replaced = store.one("SELECT t.office_id, t.campus_wide, f.original_name FROM templates t JOIN files f ON f.id=t.file_id WHERE t.id=?", travel);
  assert.deepEqual({ ...replaced }, { office_id: "HRM", campus_wide: 0, original_name: "Travel Order.pdf" });
  // Skipped rows are refused even if sent.
  assert.equal(store.applyBlankForms([again.find((r) => r.name === "Plain letter.docx")])[0].ok, false);

  // Undoing list changes: an update returns to the listed revision, an addition is removed.
  store.removeOfficialForm({ code: "F-AQA-INS-038" });
  assert.equal(listed("F-AQA-INS-038").revision, 1);
  store.removeOfficialForm({ code: "F-AQA-QAS-123" });
  assert.equal(listed("F-AQA-QAS-123"), undefined);
  assert.throws(() => store.removeOfficialForm({ code: "F-AQA-INS-006" }), /Only forms added or updated/);

  // Only the DCO imports.
  asStaff(store, "CCIS");
  await assert.rejects(() => store.scanBlankForms(dir), /Officer/);
  assert.throws(() => store.applyBlankForms([]), /Officer/);
  assert.throws(() => store.recordOfficialForm("F-AQA-QAS-124", { name: "X" }), /Officer/);
  asDco(store);
  await assert.rejects(() => store.scanBlankForms(path.join(root, "missing")), /no Word, Excel or PDF/);
});

test("adding a template from its blank form: details read, code checked, list updated", async (t) => {
  await ready;
  const { store } = fixture(t);
  // The blank form fills in the details.
  const read = await store.analyzeTemplateFile({}, at("Faculty Load.docx"));
  assert.deepEqual(
    { name: read.name, code: read.code.code, listed: read.code.listed, campus: read.campus_wide, owner: read.code.owner.code },
    { name: "Faculty Load", code: "F-AQA-INS-006", listed: true, campus: true, owner: "INS" },
  );
  const fresh = await store.analyzeTemplateFile({}, at("Clearance request.docx"));
  assert.deepEqual([fresh.name, fresh.code.newForm, fresh.keywords], ["Student Clearance Request", true, "student, clearance, request"]);
  const xlsx = await store.analyzeTemplateFile({}, at("Daily Cash Count.xlsx"));
  assert.equal(xlsx.office_id, "FIN"); // owner office exists
  assert.equal((await store.analyzeTemplateFile({}, at("Request slip photo.jpg"))).ok, false);

  // Saving checks the file against the code typed for the template.
  await assert.rejects(
    () => store.templateWithChecks("saveTemplate", { name: "Load", campus_wide: true, form_code: "F-AQA-INS-007", retention_years: 5 }, at("Faculty Load.docx")),
    /The blank form shows F-AQA-INS-006, but the template code is F-AQA-INS-007/,
  );
  await assert.rejects(
    () => store.templateWithChecks("saveTemplate", { name: "Photo", campus_wide: true, form_code: "F-AQA-QAS-022", retention_years: 5 }, at("Request slip photo.jpg")),
    /must be a Word/,
  );
  const empty = path.join(os.tmpdir(), `empty-${process.pid}.pdf`);
  const { PDFDocument } = require("pdf-lib");
  const blankPdf = await PDFDocument.create();
  blankPdf.addPage();
  fs.writeFileSync(empty, await blankPdf.save());
  t.after(() => fs.rmSync(empty, { force: true }));
  await assert.rejects(
    () => store.templateWithChecks("saveTemplate", { name: "Empty", campus_wide: true, form_code: "F-AQA-QAS-200", retention_years: 5 }, empty),
    /no readable text/,
  );
  await assert.rejects(
    () => store.templateWithChecks("saveTemplate", { name: "None", campus_wide: true, form_code: "F-AQA-QAS-200", retention_years: 5 }),
    /Attach the blank form/,
  );
  // A new BISU form joins the official list when its template is saved.
  const id = await store.templateWithChecks(
    "saveTemplate",
    { name: "Student Clearance Request", campus_wide: true, form_code: "F-AQA-QAS-123", keywords: "clearance", retention_years: 5 },
    at("Clearance request.docx"),
  );
  assert.ok(id);
  assert.equal(intel.registryEntry("F-AQA-QAS-123").name, "Student Clearance Request");
  // A newer revision updates the list.
  await store.templateWithChecks("saveTemplate", { name: "Faculty Reports Log", campus_wide: true, form_code: "F-AQA-INS-038", retention_years: 5 }, at("Faculty Reports Log.docx"));
  assert.equal(intel.registryEntry("F-AQA-INS-038").revision, 3);
  // Office forms without a BISU code are fine; their code is as typed.
  const custom = await store.templateWithChecks("saveTemplate", { name: "Office memo", office_id: "CCIS", form_code: "CCIS-MEMO-1", retention_years: 3 }, at("Plain letter.docx"));
  assert.ok(custom);
  assert.equal(intel.registryEntry("CCIS-MEMO-1"), null);
});

test("new BISU forms must look like BISU forms: header, cluster and office", async (t) => {
  await ready;
  const { store, root } = fixture(t);
  const { docx } = require("./fixtures/make-form-fixtures.cjs");
  const dir = path.join(root, "candidates");
  fs.mkdirSync(dir);
  const BISU = ["Republic of the Philippines", "BOHOL ISLAND STATE UNIVERSITY"];
  const make = (name, header, code) =>
    docx(path.join(dir, name), { header, body: ["STUDENT EXIT INTERVIEW", "Name: ________"], footer: `${code} | Rev. 0 | 10/01/26 | Page 1 of 1` });
  await make("Real new form.docx", BISU, "F-SAS-SDS-120");
  await make("Other university.docx", ["UNIVERSITY OF SOMEWHERE"], "F-AQA-QAS-124");
  await make("Unknown cluster.docx", BISU, "F-XYZ-QAS-001");
  await make("Unknown office.docx", BISU, "F-AQA-ZZZ-001");

  assert.equal(store.newFormProblem("F-SAS-SDS-120", true), null);
  assert.match(store.newFormProblem("F-AQA-QAS-124", false), /doesn't name Bohol Island State University/);
  assert.match(store.newFormProblem("F-XYZ-QAS-001", true), /XYZ is not a BISU cluster/);
  assert.match(store.newFormProblem("F-AQA-ZZZ-001", true), /ZZZ is not an office code used by BISU forms/);

  const rows = await store.scanBlankForms(dir);
  const by = (name) => rows.find((r) => r.name === name);
  assert.deepEqual([by("Real new form.docx").action, by("Real new form.docx").newForm], ["create", true]);
  for (const [name, why] of [
    ["Other university.docx", /doesn't name Bohol Island State University/],
    ["Unknown cluster.docx", /not a BISU cluster/],
    ["Unknown office.docx", /not an office code used by BISU forms/],
  ]) {
    assert.equal(by(name).action, "skip", name);
    assert.match(by(name).reason, why, name);
  }

  // As a template, a look-alike is fine for an office, but does not join the list.
  const read = await store.analyzeTemplateFile({}, path.join(dir, "Other university.docx"));
  assert.deepEqual([read.code.newForm, read.campus_wide], [false, false]);
  assert.match(read.code.notOfficial, /doesn't name Bohol Island State University/);
  await store.templateWithChecks(
    "saveTemplate",
    { name: "Exit interview", office_id: "SDS", form_code: "F-AQA-QAS-124", retention_years: 5 },
    path.join(dir, "Other university.docx"),
  );
  assert.equal(intel.registryEntry("F-AQA-QAS-124"), null);
});

// What OCR read from real phone photos of the Academic Calendar form
// (F-AQA-INS-039 Rev. 2) shown on a computer screen.
const PHOTO_1 = {
  header: "Republic of the Philippines\nBOHOL ISLAND STATE UNIVERSITY\n[Address, Zip Code, Bohol, Philippines]",
  body: "ACADEMIC CALENDAR\nAcademic Year 2026\nPrepared by: Verified by:\nF-ADAINSOXB | Rev. 2 | 070124 | Page 10f3",
  footer: "F-ADAINSOXB | Rev. 2 | 070124 | Page 10f3\nF-ADAINSOX | Rev. 2 | 0701/24 | Page 1013",
  method: "ocr",
};
const PHOTO_2 = {
  header: "Republic of he PHEPPInTS\nBOHOL ISLAND STATE UNIVERSITY",
  body: "ACADEMIC CALENDAR\n- |\nAcademic Year __2026",
  footer: "FAQANS QL] Rav. 2 070124) Page | afd\nFAQANSRLL Rev. 2 07T0VRLL Page 1 af2",
  method: "ocr",
};

test("photos with hard-to-read footers: confirmed approximately, never another form", async (t) => {
  await ready;
  // Against the expected form (Use template).
  assert.deepEqual(intel.matchExpected(PHOTO_1, "F-AQA-INS-039", "Academic Calendar", 2), {
    read: "F-ADAINSOXB | Rev. 2 | 070124 | Page 10f3",
    revision: 2,
    title: true,
  });
  assert.equal(intel.matchExpected(PHOTO_2, "F-AQA-INS-039", "Academic Calendar", 2).revision, 2);
  // Misread digits alone never pick a neighbouring form or another office's.
  assert.equal(intel.matchExpected(PHOTO_1, "F-AQA-INS-038", "Faculty Reports Log", 1), null);
  assert.equal(intel.matchExpected(PHOTO_1, "F-AQA-QAS-022", "Request Slip", 0), null);
  assert.equal(intel.matchExpected({ ...PHOTO_2, body: "" }, "F-AQA-INS-039", "Academic Calendar", 1), null);
  // Without a template: the official title shown plus a close footer.
  for (const photo of [PHOTO_1, PHOTO_2]) {
    const a = intel.analyzeText(photo, { offices: [], templates: [] });
    assert.deepEqual([a.code.code, a.code.match, a.code.revision], ["F-AQA-INS-039", "approximate", 2]);
    assert.match(a.notes.join(" "), /hard to read/);
  }

  // The template footer check accepts it, and still checks the revision.
  const { store, root } = fixture(t);
  const { docx } = require("./fixtures/make-form-fixtures.cjs");
  const blank = path.join(root, "Academic Calendar.docx");
  await docx(blank, { header: ["BOHOL ISLAND STATE UNIVERSITY"], body: ["ACADEMIC CALENDAR", "Academic Year ____"], footer: "F-AQA-INS-039 | Rev. 2 | 07/01/24 | Page 1 of 3" });
  const tid = store.saveTemplate({ name: "Academic Calendar", campus_wide: true, form_code: "F-AQA-INS-039", retention_years: 5 }, blank);
  const copy = (name, photo) => {
    const file = path.join(root, name);
    fs.writeFileSync(file, `${photo.header}\n${photo.body}\n${photo.footer}`);
    return file;
  };
  const ok = await store.checkFormCode({ template_id: tid }, copy("photo1.txt", PHOTO_1), "photo1.txt");
  assert.deepEqual([ok.ok, ok.approximate.title, ok.revision], [true, true, { copy: 2, blank: 2 }]);
  const old = { ...PHOTO_1, body: PHOTO_1.body.replace(/Rev\. 2/g, "Rev. 1"), footer: PHOTO_1.footer.replace(/Rev\. 2/g, "Rev. 1") };
  const outdated = await store.checkFormCode({ template_id: tid }, copy("photo-old.txt", old), "photo-old.txt");
  assert.equal(outdated.ok, false);
  assert.match(outdated.problem, /Rev\. 1, but the Academic Calendar template is Rev\. 2/);
  const unreadable = { header: "", body: "neds Haile Le LE", footer: "- Emo", method: "ocr" };
  const none = await store.checkFormCode({ template_id: tid }, copy("photo3.txt", unreadable), "photo3.txt");
  assert.equal(none.ok, false);
});
