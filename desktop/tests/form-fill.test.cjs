// Templates used for filing: the copy must show the template's form code, and
// a scanned, filled-in hard copy fills in the template's blank form (Word,
// Excel, PDF), stored next to the scan.
const { test, after } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const JSZip = require("jszip");
const { PDFDocument, StandardFonts } = require("pdf-lib");
const { Store } = require("../electron/store.cjs");
const intel = require("../electron/doc-intel.cjs");
const formFill = require("../electron/form-fill.cjs");
const password = "Form-fill-test-42";
const fixture = (name) => path.join(__dirname, "fixtures", name);
const BLANK = fixture("request-slip-blank.docx");
const SCAN = fixture("request-slip-filled.jpg");
const OTHER = fixture("request-slip-other-form.jpg");
after(() => intel.shutdown());

function workspace(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-fill-"));
  const store = new Store(path.join(root, "workspace"));
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.setup({ name: "DCO", email: "dco@example.test", password });
  store.saveUser({ name: "Registrar staff", email: "reg@example.test", password, role: "staff", office_id: "REG" });
  const slip = store.saveTemplate(
    { name: "Request Slip", campus_wide: true, form_code: "F-AQA-QAS-022", keywords: "request, slip", retention_years: 5 },
    BLANK,
    "Request slip.docx",
  );
  const load = store.saveTemplate({ name: "Faculty Load", campus_wide: true, form_code: "F - AQA - INS - 006", retention_years: 5 }, BLANK, "Faculty load.docx");
  return { root, store, slip, load };
}
const as = (store, email) => {
  store.logout();
  store.login({ email, password });
};
const textOf = async (file, name) => {
  const t = await intel.readFile(file, name, { ocr: false });
  return `${t.header}\n${t.body}\n${t.footer}`;
};

test("Word blank form: fields, values from a scanned copy, filled-in output", async (t) => {
  const fields = await formFill.fieldsOf(BLANK, "Request slip.docx");
  const labels = fields.map((f) => f.label);
  for (const l of ["Name", "Office / College", "Purpose", "Date requested", "Document requested (row 1)", "Copies (row 1)"])
    assert.ok(labels.includes(l), `${l} in ${labels.join(", ")}`);
  assert.ok(!labels.includes("Requested by"), "signature labels with text beside them are not blanks");

  const keyOf = (label) => fields.find((f) => f.label === label).key;
  const scan = await intel.readFile(SCAN, "scan.jpg");
  const values = formFill.valuesFrom(fields, scan.body);
  assert.match(values.name, /Santos/);
  assert.match(values.office_college, /^College of Computing and Information Sciences$/);
  assert.match(values.purpose, /script of Records/);
  assert.equal(values.date_requested, "October 6, 2026");

  const out = path.join(os.tmpdir(), `filled-${process.pid}.docx`);
  t.after(() => fs.rmSync(out, { force: true }));
  await formFill.fill(BLANK, "Request slip.docx", fields, { ...values, name: "Maria Santos", [keyOf("Document requested (row 1)")]: "Transcript of Records", [keyOf("Copies (row 1)")]: "2" }, out);
  const text = await textOf(out, "filled.docx");
  assert.match(text, /Name: Maria Santos/);
  assert.match(text, /Date requested: October 6, 2026/);
  assert.match(text, /Transcript of Records\n2/);
  assert.doesNotMatch(text.split("\n").find((l) => l.startsWith("Name:")), /___/);
  // Layout parts of the blank form are kept.
  assert.match(text, /F-AQA-QAS-022/);
  assert.match(text, /REQUEST SLIP/);
});

test("typed values: several blanks on one line, a label cut at the next label", () => {
  const fields = [
    { key: "name", label: "Name", kind: "blank" },
    { key: "date", label: "Date", kind: "blank" },
    { key: "remarks", label: "Remarks", kind: "after" },
  ];
  const values = formFill.valuesFrom(fields, "REQUEST\nName: Juan Dela Cruz   Date: 10/06/2026\nRemarks:\nUrgent, needed for board exam\nSignature");
  assert.deepEqual(values, { name: "Juan Dela Cruz", date: "10/06/2026", remarks: "Urgent, needed for board exam" });
});

test("Excel and PDF blank forms are filled in place", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fill-forms-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  // Excel: label cells with an empty cell to the right (one merged).
  const zip = new JSZip();
  const R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
  zip.file("[Content_Types].xml", `<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>`);
  zip.file("_rels/.rels", `<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/officeDocument" Target="xl/workbook.xml"/></Relationships>`);
  zip.file("xl/workbook.xml", `<?xml version="1.0"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="${R}"><sheets><sheet name="Form" sheetId="1" r:id="rId1"/></sheets></workbook>`);
  zip.file("xl/_rels/workbook.xml.rels", `<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/worksheet" Target="worksheets/sheet1.xml"/></Relationships>`);
  zip.file("xl/worksheets/sheet1.xml", `<?xml version="1.0"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>DAILY CASH COUNT</t></is></c></row><row r="2"><c r="A2" t="inlineStr"><is><t>Cashier:</t></is></c><c r="B2" s="1"/></row><row r="3"><c r="A3" t="inlineStr"><is><t>Date:</t></is></c></row></sheetData><mergeCells count="1"><mergeCell ref="B2:D2"/></mergeCells></worksheet>`);
  const xlsx = path.join(dir, "cash.xlsx");
  fs.writeFileSync(xlsx, await zip.generateAsync({ type: "nodebuffer" }));
  const xf = await formFill.fieldsOf(xlsx, "cash.xlsx");
  assert.deepEqual(xf.map((f) => [f.label, f.ref]), [["Cashier", "B2"], ["Date", "B3"]]);
  const xout = path.join(dir, "cash-filled.xlsx");
  await formFill.fill(xlsx, "cash.xlsx", xf, { cashier: "Ana Reyes", date: "October 6, 2026" }, xout);
  const sheet = await (await JSZip.loadAsync(fs.readFileSync(xout))).file("xl/worksheets/sheet1.xml").async("string");
  assert.match(sheet, /<c r="B2" s="1" t="inlineStr"><is><t xml:space="preserve">Ana Reyes<\/t><\/is><\/c>/);
  assert.match(sheet, /<c r="A3"[^]*?<\/c><c r="B3" t="inlineStr"><is><t xml:space="preserve">October 6, 2026<\/t>/);

  // PDF: "Label: ______" lines drawn as text.
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  page.drawText("REQUEST SLIP", { x: 240, y: 780, size: 14, font });
  page.drawText("Name: ______________________", { x: 60, y: 720, size: 11, font });
  page.drawText("Purpose: ______________________", { x: 60, y: 690, size: 11, font });
  const pdf = path.join(dir, "slip.pdf");
  fs.writeFileSync(pdf, await doc.save());
  const pf = await formFill.fieldsOf(pdf, "slip.pdf");
  assert.deepEqual(pf.map((f) => f.label), ["Name", "Purpose"]);
  assert.ok(pf[0].x > 90 && pf[0].x < 110, `value starts after "Name: " (${pf[0].x})`);
  const pout = path.join(dir, "slip-filled.pdf");
  await formFill.fill(pdf, "slip.pdf", pf, { name: "Maria Santos", purpose: "Transcript — 2 copies" }, pout);
  const back = await intel.readFile(pout, "slip-filled.pdf", { ocr: false });
  assert.match(back.body, /Maria Santos/);
  assert.match(back.body, /Transcript — 2 copies/);
});

test("filing under a template: the code check blocks other forms; the DCO can override", async (t) => {
  const { store, slip, load } = workspace(t);
  as(store, "reg@example.test");
  const ok = await store.checkFormCode({ template_id: slip }, SCAN, "scan.jpg");
  assert.deepEqual(
    { ...ok },
    { ok: true, want: "F-AQA-QAS-022", found: ["F-AQA-QAS-022"], revision: { copy: 0, blank: 0 }, approximate: null, template: "Request Slip", problem: null },
  );

  // A copy of another form.
  await assert.rejects(
    () => store.fileWithChecks("createDocument", { title: "Slip", office_id: "REG", template_id: slip }, OTHER, "other.jpg"),
    /This copy shows F-AQA-INS-006, not F-AQA-QAS-022 \(Request Slip\)/,
  );
  // No code on the copy at all.
  const letter = path.join(os.tmpdir(), `letter-${process.pid}.txt`);
  fs.writeFileSync(letter, "Dear Sir, please release my transcript.");
  t.after(() => fs.rmSync(letter, { force: true }));
  await assert.rejects(
    () => store.fileWithChecks("createDocument", { title: "Letter", office_id: "REG", template_id: slip }, letter, "letter.txt"),
    /The form code F-AQA-QAS-022 \(Request Slip\) isn't visible on this copy/,
  );
  // Staff cannot override.
  await assert.rejects(
    () => store.fileWithChecks("createDocument", { title: "Slip", office_id: "REG", template_id: slip, override_code: true }, OTHER, "other.jpg"),
    /not F-AQA-QAS-022/,
  );
  // Without a template nothing is checked.
  const plain = await store.fileWithChecks("createDocument", { title: "Letter", office_id: "REG" }, letter, "letter.txt");
  assert.ok(plain);
  // Changing the template of a filed document is checked too.
  await assert.rejects(
    () => store.fileWithChecks("updateDocument", { id: plain, title: "Letter", office_id: "REG", template_id: load }),
    /F-AQA-INS-006 \(Faculty Load\) isn't visible/,
  );
  assert.equal(store.listDocuments().length, 1);

  // The DCO may file it anyway; the override is in the document history.
  as(store, "dco@example.test");
  const forced = await store.fileWithChecks(
    "createDocument",
    { title: "Wrong form, kept on record", office_id: "REG", template_id: slip, override_code: true },
    OTHER,
    "other.jpg",
  );
  const history = store.details({ id: forced }).history.map((h) => `${h.action}: ${h.detail}`);
  assert.ok(history.some((h) => /Form code check overridden: F-AQA-QAS-022 \(Request Slip\) not found on the copy; it shows F-AQA-INS-006/.test(h)), history.join("\n"));
  // A template whose code was typed with spaces matches the official code.
  const digital = path.join(os.tmpdir(), `load-${process.pid}.txt`);
  fs.writeFileSync(digital, "FACULTY LOAD\nF-AQA-INS-006 | Rev. 2 | 07/01/24");
  t.after(() => fs.rmSync(digital, { force: true }));
  assert.ok(await store.fileWithChecks("createDocument", { title: "Load", office_id: "CCIS", template_id: load }, digital, "load.txt"));
});

test("a scanned hard copy fills in the template, stored next to the scan", async (t) => {
  const { store, slip, root } = workspace(t);
  as(store, "reg@example.test");
  const read = await store.templateFields({ template_id: slip }, SCAN, "Request slip scan.jpg");
  assert.equal(read.method, "ocr");
  assert.equal(read.template.blank, "Request slip.docx");
  const values = Object.fromEntries(read.fields.map((f) => [f.key, f.value]));
  assert.equal(values.date_requested, "October 6, 2026");
  // The person corrects OCR mistakes before filing.
  values.name = "Maria Santos";
  values.purpose = "Transcript of Records";
  values.not_a_field = "ignored";
  const did = await store.fileWithChecks(
    "createDocument",
    { title: "Request slip - Maria Santos", office_id: "REG", template_id: slip, form_values: values },
    SCAN,
    "Request slip scan.jpg",
  );
  const [rev] = store.details({ id: did }).revisions;
  assert.equal(rev.original_name, "Request slip scan.jpg"); // the scan stays the official file
  assert.equal(rev.filled_name, "Request slip (filled from scan).docx");
  const filled = store.fileFor(did, `filled:${rev.id}`);
  assert.equal(filled.original_name, "Request slip (filled from scan).docx");
  const text = await textOf(filled.path, filled.original_name);
  assert.match(text, /Name: Maria Santos/);
  assert.match(text, /Purpose: Transcript of Records/);
  assert.doesNotMatch(text, /ignored/);
  assert.equal(store.fileFor(did).original_name, "Request slip scan.jpg");
  assert.equal(fs.readdirSync(path.join(os.tmpdir(), "bisu-dms-filled")).filter((f) => f.endsWith(".docx")).length, 0, "temporary filled file removed");

  // Other offices cannot open it; templates of other offices are refused.
  store.logout();
  store.login({ email: "dco@example.test", password });
  const hr = store.saveTemplate({ name: "HR form", office_id: "HRM", form_code: "F-ADF-HRM-001", retention_years: 5 }, BLANK, "hr.docx");
  as(store, "reg@example.test");
  await assert.rejects(() => store.templateFields({ template_id: hr }, SCAN, "scan.jpg"), /Choose one of your templates/);
  assert.throws(() => store.fileFor(did, "filled:missing"), /File not found/);

  // A template without a blank form says so; a digital copy needs no filling.
  as(store, "dco@example.test");
  // (Templates from before blank forms were required.)
  const bare = store.saveTemplate({ name: "Bare", campus_wide: true, form_code: "F-AQA-QAS-022-X", retention_years: 5 }, BLANK, "bare.docx");
  store.run("UPDATE templates SET file_id=NULL WHERE id=?", bare);
  assert.match((await store.templateFields({ template_id: bare }, SCAN, "scan.jpg")).reason, /no blank form file/);

  // Permanent deletion removes the filled-in form too.
  const filledStored = path.join(root, "workspace", "files", store.one("SELECT f.stored_name FROM revisions r JOIN files f ON f.id=r.filled_file_id WHERE r.document_id=?", did).stored_name);
  assert.ok(fs.existsSync(filledStored));
  store.setStatus({ id: did, status: "archived" });
  store.run("UPDATE documents SET archived_at=? WHERE id=?", new Date(Date.now() - 6 * 365.25 * 86400000).toISOString(), did);
  store.purgeDocuments({ ids: [did], confirm: "DELETE" });
  assert.equal(fs.existsSync(filledStored), false);
});

test("the same footer: a copy on another revision than the template's blank form is blocked", async (t) => {
  const { store, root, slip } = workspace(t);
  // The template's blank form was updated to Rev. 1; the paper copy is Rev. 0.
  const zip = await JSZip.loadAsync(fs.readFileSync(BLANK));
  const footers = Object.keys(zip.files).filter((n) => /^word\/footer\d*\.xml$/.test(n));
  for (const n of footers) zip.file(n, (await zip.file(n).async("string")).replace("Rev. 0", "Rev. 1"));
  const rev1 = path.join(root, "Request slip rev1.docx");
  fs.writeFileSync(rev1, await zip.generateAsync({ type: "nodebuffer" }));
  const slip1 = store.saveTemplate({ id: slip, name: "Request Slip (Rev. 1)", campus_wide: true, form_code: "F-AQA-QAS-022", retention_years: 5 }, rev1);
  as(store, "reg@example.test");
  const check = await store.checkFormCode({ template_id: slip1 }, SCAN, "scan.jpg");
  assert.deepEqual([check.ok, check.revision], [false, { copy: 0, blank: 1 }]);
  assert.match(check.problem, /This copy is F-AQA-QAS-022 Rev\. 0, but the Request Slip \(Rev\. 1\) template is Rev\. 1/);
  await assert.rejects(
    () => store.fileWithChecks("createDocument", { title: "Old slip", office_id: "REG", template_id: slip1 }, SCAN, "scan.jpg"),
    /Rev\. 0, but the Request Slip \(Rev\. 1\) template is Rev\. 1/,
  );
  as(store, "dco@example.test");
  const did = await store.fileWithChecks("createDocument", { title: "Old slip", office_id: "REG", template_id: slip1, override_code: true }, SCAN, "scan.jpg");
  assert.ok(store.details({ id: did }).history.some((h) => /the copy is Rev\. 0, the template Rev\. 1/.test(h.detail)));
});

// A minimal Word file with the given body XML (for real-form layouts).
async function wordFile(file, bodyXml) {
  const zip = new JSZip();
  const R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
  zip.file("[Content_Types].xml", `<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>`);
  zip.file("_rels/.rels", `<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/officeDocument" Target="word/document.xml"/></Relationships>`);
  zip.file("word/document.xml", `<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>${bodyXml}</w:body></w:document>`);
  fs.writeFileSync(file, await zip.generateAsync({ type: "nodebuffer" }));
}
const P = (t) => `<w:p><w:r><w:t xml:space="preserve">${t}</w:t></w:r></w:p>`;
const TC = (inner) => `<w:tc><w:tcPr/>${inner || "<w:p/>"}</w:tc>`;
const TR = (...cells) => `<w:tr>${cells.join("")}</w:tr>`;
const TBL = (...rows) => `<w:tbl><w:tblPr/>${rows.join("")}</w:tbl>`;

test("real form layouts: headings below a title row, nested tables, repeated sections, printed placeholders", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fill-real-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const blank = path.join(dir, "Academic Calendar.docx");
  const calendar = (n) =>
    TBL(
      TR(TC(P("Academic Year __________"))),
      TR(TC(P("Activities")), TC(P("Inclusive Dates")), TC(P("No. of Work Days (Weeks)"))),
      TR(TC(), TC(), TC()),
      TR(TC(), TC(), TC()),
    ) +
    P("Prepared by:\t\t\t Verified by:") +
    P("&lt;Name &amp; Signature of DOI&gt;") +
    P("Approved:") +
    P("&lt;Name &amp; Signature of University President&gt;") +
    P(`Section ${n}`);
  // A table nested in a table cell, with its own headings.
  const nested = TBL(TR(TC(TBL(TR(TC(P("Test Questions")), TC(P("Date of Exam"))), TR(TC(), TC())))));
  await wordFile(blank, P("ACADEMIC CALENDAR") + calendar(1) + calendar(2) + nested);
  const fields = await formFill.fieldsOf(blank, "Academic Calendar.docx");
  const labels = fields.map((f) => f.label);
  assert.deepEqual(labels.filter((l) => l.startsWith("Academic Year")), ["Academic Year (part 1)", "Academic Year (part 2)"]);
  assert.deepEqual(labels.filter((l) => l.startsWith("Activities")), ["Activities (row 1)", "Activities (row 2)", "Activities (row 1)", "Activities (row 2)"]);
  assert.ok(labels.includes("Test Questions (row 1)") && labels.includes("Date of Exam (row 1)"), "nested table");
  assert.ok(!labels.some((l) => /Prepared by|Verified by/.test(l)), "a line with two labels is not one field");
  assert.ok(labels.includes("Approved (part 1)"));

  // What a phone photo of page 1 reads, with word positions for the table.
  const text = [
    "ACADEMIC CALENDAR",
    "Academic Year 2026",
    "Activities Inclusive Dates No. of Work Days",
    "Enrollment June 1-5 1",
    "Classes start June 8 18",
    "Prepared by: Verified by:",
    "<Name & Signature of DOI>",
    "Approved:",
    "<Name & Signature of University President>",
  ].join("\n");
  const word = (w, x0, y0) => ({ text: w, bbox: { x0, y0, x1: x0 + w.length * 12, y1: y0 + 20 } });
  const line = (y, ...words) => ({ text: words.map((w) => w.text).join(" "), bbox: { x0: words[0].bbox.x0, y0: y, x1: words.at(-1).bbox.x1, y1: y + 20 }, words });
  const layout = [[
    line(100, word("ACADEMIC", 200, 100), word("CALENDAR", 320, 100)),
    line(140, word("Academic", 150, 140), word("Year", 260, 140), word("2026", 320, 140)),
    line(200, word("Activities", 100, 200), word("Inclusive", 420, 200), word("Dates", 540, 200), word("No.", 760, 200), word("of", 810, 200), word("Work", 840, 200), word("Days", 900, 200)),
    line(240, word("Enrollment", 100, 240), word("June", 420, 240), word("1-5", 480, 240), word("1", 830, 240)),
    line(280, word("Classes", 100, 280), word("start", 190, 280), word("June", 420, 280), word("8", 480, 280), word("18", 830, 280)),
    line(340, word("Prepared", 100, 340), word("by:", 200, 340), word("Verified", 500, 340), word("by:", 600, 340)),
  ]];
  const printed = await intel.readFile(blank, "Academic Calendar.docx");
  const values = formFill.valuesFrom(fields, text, { blankText: `${printed.header}\n${printed.body}`, layout });
  const key = (label, nth = 0) => fields.filter((f) => f.label === label)[nth].key;
  assert.equal(values[key("Academic Year (part 1)")], "2026");
  assert.equal(values[key("Academic Year (part 2)")], undefined, "only the photographed section");
  assert.equal(values[key("Activities (row 1)")], "Enrollment");
  assert.equal(values[key("Inclusive Dates (row 1)")], "June 1-5");
  assert.equal(values[key("No. of Work Days (Weeks) (row 1)")], "1");
  assert.equal(values[key("Activities (row 2)")], "Classes start");
  assert.equal(values[key("No. of Work Days (Weeks) (row 2)")], "18");
  assert.equal(values[key("Approved (part 1)")], undefined, "printed placeholder is not a value");

  // The filled form keeps the table and puts values in their cells.
  const out = path.join(dir, "filled.docx");
  await formFill.fill(blank, "Academic Calendar.docx", fields, values, out);
  const back = await intel.readFile(out, "filled.docx", { ocr: false });
  assert.match(back.body, /Academic Year 2026/);
  assert.match(back.body, /Activities\nInclusive Dates\nNo\. of Work Days \(Weeks\)\nEnrollment\nJune 1-5\n1\nClasses start\nJune 8\n18/);
});

test("the filled-in form can be previewed before filing", async (t) => {
  const { store, slip } = workspace(t);
  as(store, "reg@example.test");
  const read = await store.templateFields({ template_id: slip }, SCAN, "scan.jpg");
  const values = Object.fromEntries(read.fields.map((f) => [f.key, f.value]));
  values[read.fields.find((f) => f.label === "Name").key] = "Maria Santos";
  assert.ok(read.fields.some((f) => f.table && f.column === "Copies"), "table cells carry their column");
  const preview = await store.previewFilledForm({ template_id: slip, form_values: values });
  assert.equal(preview.name, "Request slip (filled from scan).docx");
  const bytes = Buffer.from(preview.data, "base64");
  const docXml = await (await JSZip.loadAsync(bytes)).file("word/document.xml").async("string");
  assert.match(docXml, /Maria Santos/);
  await assert.rejects(() => store.previewFilledForm({ template_id: slip, form_values: {} }), /Type at least one value/);
  assert.equal(fs.readdirSync(path.join(os.tmpdir(), "bisu-dms-filled")).filter((f) => f.endsWith(".docx")).length, 0, "nothing left behind");
});

test("Excel blank forms: a table under its headings (merged heading, numbered rows) is filled", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fill-xlsx-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
  const cell = (ref, text, style = ' s="1"') => (text === null ? `<c r="${ref}"${style}/>` : `<c r="${ref}"${style} t="inlineStr"><is><t>${text}</t></is></c>`);
  const rows = [
    `<row r="1">${cell("A1", "DAILY CASH COUNT", "")}</row>`,
    `<row r="2">${cell("A2", "Cashier:", "")}${cell("B2", null)}</row>`,
    `<row r="4">${cell("A4", "No.")}${cell("B4", "Denomination")}${cell("C4", null)}${cell("D4", "Pieces")}${cell("E4", "Amount")}</row>`,
    ...[1, 2, 3].map((n) => `<row r="${4 + n}">${cell(`A${4 + n}`, String(n))}${cell(`B${4 + n}`, null)}${cell(`C${4 + n}`, null)}${cell(`D${4 + n}`, null)}${cell(`E${4 + n}`, null)}</row>`),
    `<row r="8">${cell("A8", "Total")}${cell("B8", null)}${cell("D8", null)}${cell("E8", null)}</row>`,
  ];
  const zip = new JSZip();
  zip.file("[Content_Types].xml", `<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>`);
  zip.file("_rels/.rels", `<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/officeDocument" Target="xl/workbook.xml"/></Relationships>`);
  zip.file("xl/workbook.xml", `<?xml version="1.0"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="${R}"><sheets><sheet name="Count" sheetId="1" r:id="rId1"/></sheets></workbook>`);
  zip.file("xl/_rels/workbook.xml.rels", `<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/worksheet" Target="worksheets/sheet1.xml"/></Relationships>`);
  zip.file("xl/worksheets/sheet1.xml", `<?xml version="1.0"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>${rows.join("")}</sheetData><mergeCells count="1"><mergeCell ref="B4:C4"/></mergeCells></worksheet>`);
  const xlsx = path.join(dir, "Daily cash count.xlsx");
  fs.writeFileSync(xlsx, await zip.generateAsync({ type: "nodebuffer" }));

  const fields = await formFill.fieldsOf(xlsx, "Daily cash count.xlsx");
  const labels = fields.map((f) => f.label);
  assert.deepEqual(labels, [
    "Cashier",
    "Denomination (row 1)", "Pieces (row 1)", "Amount (row 1)",
    "Denomination (row 2)", "Pieces (row 2)", "Amount (row 2)",
    "Denomination (row 3)", "Pieces (row 3)", "Amount (row 3)",
    "Denomination (Total)", "Pieces (Total)", "Amount (Total)",
  ]);
  assert.ok(!labels.some((l) => /^(No\.|Amount)$/.test(l)), "headings are not fields");
  // Values from a typed copy with numbered rows.
  const values = formFill.valuesFrom(fields, "DAILY CASH COUNT\nCashier: Ana Reyes\nNo. Denomination Pieces Amount\n1 One thousand 3 3000\n2 Five hundred 4 2000");
  const key = (label) => fields.find((f) => f.label === label).key;
  assert.equal(values[key("Cashier")], "Ana Reyes");
  assert.equal(values[key("Amount (row 1)")], "3000");
  const out = path.join(dir, "filled.xlsx");
  await formFill.fill(xlsx, "Daily cash count.xlsx", fields, { ...values, [key("Denomination (row 2)")]: "Five hundred", [key("Pieces (row 2)")]: "4" }, out);
  const sheetXml = await (await JSZip.loadAsync(fs.readFileSync(out))).file("xl/worksheets/sheet1.xml").async("string");
  assert.match(sheetXml, /<c r="B2" s="1" t="inlineStr"><is><t xml:space="preserve">Ana Reyes<\/t>/);
  assert.match(sheetXml, /<c r="B6" s="1" t="inlineStr"><is><t xml:space="preserve">Five hundred<\/t>/);
  assert.match(sheetXml, /<c r="D6" s="1" t="inlineStr"><is><t xml:space="preserve">4<\/t>/);
});

test("an official template's blank form must show its code; wrong files are flagged", async (t) => {
  const { store, root } = workspace(t);
  const guide = path.join(root, "User guide.docx");
  fs.copyFileSync(path.join(__dirname, "fixtures/preview.docx"), guide);
  await assert.rejects(
    () => store.templateWithChecks("saveTemplate", { name: "Masterlist of External Documents", campus_wide: true, form_code: "F-ADF-DCO-002", retention_years: 5 }, guide, "User guide.docx"),
    /doesn't show the code F-ADF-DCO-002, so it isn't the Masterlist of External Documents form/,
  );
  // Office forms with their own codes don't need a BISU code.
  assert.ok(await store.templateWithChecks("saveTemplate", { name: "Office request", office_id: "REG", form_code: "REG-REQ-1", retention_years: 5 }, guide, "User guide.docx"));
  // Saved before the rule: the library flags it.
  const wrong = store.saveTemplate({ name: "Masterlist of External Documents", campus_wide: true, form_code: "F-ADF-DCO-002", retention_years: 5 }, guide, "User guide.docx");
  const problems = await store.checkTemplateBlanks();
  assert.match(problems[wrong], /doesn't show F-ADF-DCO-002/);
  // The workspace's "Faculty Load" template was given the Request Slip file.
  const { load } = { load: store.one("SELECT id FROM templates WHERE form_code LIKE 'F - AQA - INS - 006' OR form_code='F-AQA-INS-006'").id };
  assert.match(problems[load], /shows F-AQA-QAS-022, not F-AQA-INS-006/);
  assert.equal(Object.keys(problems).length, 2, "the Request Slip template itself is fine");
});

