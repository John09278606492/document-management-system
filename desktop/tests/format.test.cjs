// Consistent formatting of typed names, titles and codes, on the server.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const f = require("../electron/format.mjs");
const { Store } = require("../electron/store.cjs");

test("person names: capitalized, suffixes, initials, deliberate mixed case kept", () => {
  const cases = {
    "jUAN dela cruz jr.": "Juan Dela Cruz Jr.",
    "MARIA  santos-reyes": "Maria Santos-Reyes",
    "john o'neil iii": "John O'Neil III",
    "ana b reyes": "Ana B. Reyes",
    "ma. clara de los santos": "Ma. Clara De Los Santos",
    "Ronald McDonald": "Ronald McDonald",
    "  pedro   penduko  ": "Pedro Penduko",
    "ccis records clerk": "CCIS Records Clerk",
    "reyes,ana": "Reyes, Ana",
  };
  for (const [typed, want] of Object.entries(cases)) assert.equal(f.personName(typed, ["CCIS"]), want, typed);
});

test("titles: small words, acronyms, all-capitals text converted", () => {
  const cases = {
    "office of the registrar": "Office of the Registrar",
    "COLLEGE OF COMPUTING AND INFORMATION SCIENCES": "College of Computing and Information Sciences",
    "HTE FEEDBACK FORM": "HTE Feedback Form",
    "hte feedback form": "HTE Feedback Form",
    "request for OJT endorsement": "Request for OJT Endorsement",
    "FACULTY LOAD": "Faculty Load",
    "ccis faculty load": "CCIS Faculty Load",
    "form to fill in": "Form to Fill In",
  };
  for (const [typed, want] of Object.entries(cases)) assert.equal(f.titleText(typed, ["CCIS"]), want, typed);
});

test("sentences, codes, emails, keywords, paragraphs", () => {
  assert.equal(f.sentence("  faculty   development plan"), "Faculty development plan");
  assert.equal(f.sentence("FDP 2026 summary"), "FDP 2026 summary");
  assert.equal(f.code("f - aqa - ins - 6"), "F-AQA-INS-6");
  assert.equal(f.code("f–adf–hrm–015"), "F-ADF-HRM-015");
  assert.equal(f.code("ccis"), "CCIS");
  assert.equal(f.email(" Ana@BISU.edu.ph "), "ana@bisu.edu.ph");
  assert.equal(f.keywords("Leave, VACATION,leave; sick\n  Absence "), "leave, vacation, sick, absence");
  assert.equal(f.paragraph("  first   line \n\n\n\n second  line  "), "first line\n\nsecond line");
});

test("the server stores formatted values, whatever the screen sent", (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-format-"));
  const store = new Store(path.join(root, "workspace"));
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.setup({ name: "ana   REYES", email: "Ana.Reyes@BISU.edu.ph", password: "Format-test-42" });
  const me = store.state().user;
  assert.deepEqual([me.name, me.email], ["Ana Reyes", "ana.reyes@bisu.edu.ph"]);
  const uid = store.saveUser({ name: "juan dela cruz jr", email: "JUAN@bisu.edu.ph", password: "Format-test-42", role: "staff", office_id: "CCIS" });
  assert.equal(store.one("SELECT name FROM users WHERE id=?", uid).name, "Juan Dela Cruz Jr.");
  store.saveOffice({ code: "gso ", name: "GENERAL SERVICES OFFICE", cluster: "ADF", retention_years: 5 });
  assert.equal(store.one("SELECT name FROM offices WHERE code='GSO'").name, "General Services Office");
  const tid = store.saveTemplate(
    { name: "ccis faculty load", office_id: "CCIS", form_code: "f - aqa - ins - 6", keywords: "Load, LOAD, faculty", retention_years: 5 },
    path.join(__dirname, "fixtures/preview.docx"),
  );
  const t1 = store.one("SELECT name, form_code, keywords FROM templates WHERE id=?", tid);
  assert.deepEqual({ ...t1 }, { name: "CCIS Faculty Load", form_code: "F-AQA-INS-6", keywords: "load, faculty" });
  const file = path.join(root, "memo.txt");
  fs.writeFileSync(file, "memo");
  const did = store.createDocument({ title: "  faculty   development plan", office_id: "CCIS", description: " notes  here " }, file);
  const d = store.one("SELECT title, description FROM documents WHERE id=?", did);
  assert.deepEqual({ ...d }, { title: "Faculty development plan", description: "notes here" });
  // Passwords are never formatted.
  store.logout();
  assert.ok(store.login({ email: "JUAN@BISU.EDU.PH", password: "Format-test-42" }));
});
