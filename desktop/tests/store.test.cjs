const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { DatabaseSync } = require("node:sqlite");
const { Store, dateAfter } = require("../electron/store.cjs");
const password = "Test-password-42";
// A template's blank form (templates must carry one).
const blankForm = path.join(__dirname, "fixtures/preview.docx");
function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-dms-test-"));
  const store = new Store(path.join(root, "workspace"));
  t.after(() => store.close());
  store.setup({ name: "Test DCO", email: "dco@example.test", password });
  const file = path.join(root, "memo.txt");
  fs.writeFileSync(file, "Test document, version one.");
  return { store, root, file };
}
test("first-run setup, password hashing, login, and no unauthenticated reads", (t) => {
  const { store } = fixture(t);
  assert.equal(store.state().offices.length, 37);
  assert.notEqual(store.one("SELECT password FROM users").password, password);
  assert.throws(() => store.setup({}), /configured/);
  store.logout();
  assert.throws(() => store.state(), /sign in/);
  assert.throws(
    () => store.login({ email: "dco@example.test", password: "wrong" }),
    /incorrect/,
  );
  assert.equal(
    store.login({ email: "DCO@example.test", password }).role,
    "super_admin",
  );
});
test("managed files survive source removal; revisions and archive restore are preserved", (t) => {
  const { store, root, file } = fixture(t);
  const did = store.createDocument(
    { title: "Office memo", office_id: "HRM" },
    file,
  );
  fs.unlinkSync(file);
  assert.equal(
    fs.readFileSync(store.fileFor(did).path, "utf8"),
    "Test document, version one.",
  );
  const second = path.join(root, "new.txt");
  fs.writeFileSync(second, "Version two");
  store.addRevision({ id: did, note: "Updated dates" }, second);
  const revisions = store.details({ id: did }).revisions;
  assert.equal(revisions.length, 2);
  assert.equal(revisions[0].version, 2);
  assert.equal(
    fs.readFileSync(store.fileFor(did, revisions[1].id).path, "utf8"),
    "Test document, version one.",
  );
  store.setStatus({ id: did, status: "approved" });
  store.setStatus({ id: did, status: "archived" });
  assert.throws(
    () => store.addRevision({ id: did, note: "No" }, second),
    /Restore/,
  );
  store.setStatus({ id: did, status: "approved" });
  assert.equal(store.listDocuments()[0].status, "approved");
});
test("office scoping enforced for documents, revisions, reviews, administration, and routing receipts", (t) => {
  const { store, file } = fixture(t);
  const did = store.createDocument(
    { title: "Private HR record", office_id: "HRM" },
    file,
  );
  const other = store.createDocument(
    { title: "College memo", office_id: "CCIS" },
    file,
  );
  store.saveUser({
    name: "College staff",
    email: "staff@example.test",
    password,
    role: "staff",
    office_id: "CCIS",
  });
  store.route({ id: did, office_id: "CCIS" });
  store.logout();
  store.login({ email: "staff@example.test", password });
  assert.equal(store.listDocuments().length, 2);
  assert.ok(store.fileFor(did));
  store.markOpened(did);
  assert.ok(store.details({ id: did }).destination_opened_at);
  assert.throws(
    () => store.addRevision({ id: did, note: "Attempt" }, file),
    /outside/,
  );
  assert.throws(
    () => store.setStatus({ id: other, status: "approved" }),
    /administrator/,
  );
  assert.throws(() => store.saveOffice({}), /Officer/);
  assert.throws(() => store.backup(os.tmpdir()), /Officer/);
  assert.throws(
    () => store.fileFor(other, store.details({ id: did }).revisions[0].id),
    /not found/,
  );
});
test("office users cannot discover unrouted files; disabled accounts are rejected immediately", (t) => {
  const { store, file } = fixture(t);
  const did = store.createDocument(
    { title: "HR memo", office_id: "HRM" },
    file,
  );
  const uid = store.saveUser({
    name: "Staff",
    email: "staff@example.test",
    password,
    role: "staff",
    office_id: "CCIS",
  });
  store.logout();
  store.login({ email: "staff@example.test", password });
  assert.equal(store.listDocuments().length, 0);
  assert.throws(() => store.details({ id: did }), /outside/);
  assert.throws(() => store.fileFor(did), /outside/);
  store.run("UPDATE users SET active=0 WHERE id=?", uid);
  assert.throws(() => store.state(), /sign in/);
});
test("templates, classification, retention, and request fulfillment use local data", (t) => {
  const { store, file } = fixture(t);
  const tid = store.saveTemplate(
    {
      name: "Leave form",
      office_id: "HRM",
      form_code: "F-ADF-HRM-015",
      keywords: "leave, vacation",
      retention_years: 3,
    },
    blankForm,
  );
  // A template is its blank form: no file, or a non-document file, is refused.
  assert.throws(
    () => store.saveTemplate({ name: "Empty", office_id: "HRM", form_code: "F-ADF-HRM-099", retention_years: 3 }),
    /Attach the blank form/,
  );
  assert.throws(
    () => store.saveTemplate({ name: "Text", office_id: "HRM", form_code: "F-ADF-HRM-098", retention_years: 3 }, file),
    /must be a Word \(\.docx\), Excel \(\.xlsx\) or PDF file/,
  );
  assert.equal(
    store.classify({ text: "F-ADF-HRM-015 signed copy" }).template_id,
    tid,
  );
  assert.equal(store.classify({ text: "Vacation request" }).office_id, "HRM");
  const did = store.createDocument(
    { title: "Leave application", office_id: "HRM", template_id: tid },
    file,
  );
  assert.equal(
    store.details({ id: did }).retention_date,
    dateAfter(new Date(), 3),
  );
  store.createRequest({
    title: "Leave record",
    description: "Please provide the signed copy.",
    target_office_id: "HRM",
  });
  const request = store.state().requests[0];
  store.fulfillRequest({ id: request.id, document_id: did });
  assert.equal(store.state().requests[0].status, "fulfilled");
  assert.throws(
    () => store.fulfillRequest({ id: request.id, document_id: did }),
    /Pending/,
  );
  assert.equal(dateAfter("2024-02-29T00:00:00.000Z", 1), "2025-02-28");
});
test("invalid files and invalid metadata leave no records, orphan files, or spent control numbers", (t) => {
  const { store, root, file } = fixture(t);
  assert.throws(
    () =>
      store.createDocument(
        { title: "Bad template", office_id: "HRM", template_id: "absent" },
        file,
      ),
    /Template/,
  );
  assert.throws(
    () =>
      store.createDocument(
        { title: "Bad date", office_id: "HRM", retention_date: "2026-02-30" },
        file,
      ),
    /valid/,
  );
  const bad = path.join(root, "bad.exe");
  fs.writeFileSync(bad, "blocked");
  assert.throws(
    () => store.createDocument({ title: "Bad", office_id: "HRM" }, bad),
    /Supported/,
  );
  assert.equal(store.listDocuments().length, 0);
  assert.equal(fs.readdirSync(path.join(root, "workspace", "files")).length, 0);
  const did = store.createDocument({ title: "Valid", office_id: "HRM" }, file);
  assert.ok(store.details({ id: did }).code.endsWith("-0001"));
});
test("backup contains an independently readable SQLite snapshot and all files", (t) => {
  const { store, root, file } = fixture(t);
  store.createDocument({ title: "Backup test", office_id: "CCIS" }, file);
  assert.throws(
    () => store.backup(path.join(root, "workspace", "files")),
    /outside/,
  );
  const backup = store.backup(root);
  const db = new DatabaseSync(path.join(backup, "dms.sqlite"), {
    readOnly: true,
  });
  assert.equal(
    db.prepare("PRAGMA integrity_check").get().integrity_check,
    "ok",
  );
  assert.equal(db.prepare("SELECT count(*) n FROM documents").get().n, 1);
  const saved = db.prepare("SELECT * FROM files").get();
  assert.equal(
    fs.readFileSync(path.join(backup, "files", saved.stored_name), "utf8"),
    "Test document, version one.",
  );
  db.close();
  assert.equal(
    JSON.parse(fs.readFileSync(path.join(backup, "manifest.json"))).application,
    "bisu-dms-desktop",
  );
});
test("sequence survives reopen and prior audit and records remain readable", (t) => {
  const { store, root, file } = fixture(t);
  store.createDocument({ title: "First record", office_id: "CCIS" }, file);
  const uid = store.userId;
  store.close();
  store.db = new DatabaseSync(path.join(root, "workspace", "dms.sqlite"));
  store.db.exec("PRAGMA foreign_keys=ON");
  store.userId = uid;
  const did = store.createDocument(
    { title: "Second record", office_id: "CCIS" },
    file,
  );
  assert.ok(store.details({ id: did }).code.endsWith("-0002"));
  assert.equal(store.listDocuments().length, 2);
  assert.equal(
    store.one("SELECT COUNT(*) n FROM audit WHERE action='Document filed'").n,
    2,
  );
});

test("staff can file and revise in their office but cannot administer, review, route or request", (t) => {
  const { store, file } = fixture(t);
  store.saveUser({
    name: "Staff",
    email: "staff@example.test",
    password,
    role: "staff",
    office_id: "CCIS",
  });
  store.logout();
  store.login({ email: "staff@example.test", password });
  const did = store.createDocument(
    { title: "Scanned staff document", office_id: "CCIS" },
    file,
  );
  store.addRevision({ id: did, note: "Re-scanned page" }, file);
  assert.throws(
    () =>
      store.createDocument({ title: "Wrong office", office_id: "HRM" }, file),
    /outside/,
  );
  for (const action of [
    () => store.saveOffice({}),
    () => store.saveTemplate({}),
    () => store.reviewRegistration({}),
  ])
    assert.throws(action, /Officer/);
  for (const action of [
    () => store.setStatus({ id: did, status: "approved" }),
    () => store.route({ id: did, office_id: "HRM" }),
    () =>
      store.createRequest({
        title: "Request",
        description: "Report",
        target_office_id: "HRM",
      }),
    () => store.fulfillRequest({}),
    () => store.saveUser({}),
  ])
    assert.throws(action, /administrator/);
  assert.equal(store.state().storage.totalBytes, null);
  assert.equal(store.state().users.length, 0);
});
test("shared documents retain each receiving office and read receipts after further routing", (t) => {
  const { store, file } = fixture(t);
  const admin = store.userId;
  const ccis = store.saveUser({
    name: "CCIS",
    email: "ccis@example.test",
    password,
    role: "admin",
    office_id: "CCIS",
  });
  const fin = store.saveUser({
    name: "FIN",
    email: "fin@example.test",
    password,
    role: "admin",
    office_id: "FIN",
  });
  const id = store.createDocument(
    { title: "Shared HR memo", office_id: "HRM" },
    file,
  );
  store.route({ id, office_id: "CCIS" });
  store.userId = ccis;
  store.markOpened(id);
  assert.ok(store.listDocuments()[0].shared_opened_at);
  store.userId = admin;
  store.route({ id, office_id: "FIN" });
  store.userId = ccis;
  assert.ok(store.fileFor(id));
  assert.equal(store.listDocuments()[0].shared_office_id, "CCIS");
  assert.ok(store.listDocuments()[0].shared_opened_at);
  store.userId = fin;
  assert.equal(store.listDocuments()[0].shared_opened_at, null);
  store.markOpened(id);
  store.userId = admin;
  store.addRevision({ id, note: "Updated shared copy" }, file);
  assert.equal(
    store.details({ id }).shares.filter((s) => s.opened_at).length,
    0,
  );
  store.setStatus({ id, status: "approved" });
  store.setStatus({ id, status: "archived" });
  store.setStatus({ id, status: "archived" });
  store.setStatus({ id, status: "approved" });
  assert.equal(store.details({ id }).status, "approved");
});
test("request delivery uses the requesting office at creation even after an account transfer", (t) => {
  const { store, file } = fixture(t);
  const dco = store.userId;
  const sender = store.saveUser({
    name: "Sender",
    email: "sender@example.test",
    password,
    role: "admin",
    office_id: "CCIS",
  });
  const colleague = store.saveUser({
    name: "Colleague",
    email: "colleague@example.test",
    password,
    role: "admin",
    office_id: "CCIS",
  });
  store.userId = sender;
  store.createRequest({
    title: "CCIS request",
    description: "HR report",
    target_office_id: "HRM",
  });
  const request = store.state().requests[0];
  store.userId = colleague;
  assert.equal(store.state().requests[0].id, request.id);
  store.userId = dco;
  store.saveUser({
    id: sender,
    name: "Sender",
    email: "sender@example.test",
    role: "admin",
    office_id: "FIN",
  });
  const doc = store.createDocument(
    { title: "HR response", office_id: "HRM" },
    file,
  );
  store.fulfillRequest({ id: request.id, document_id: doc });
  assert.equal(store.details({ id: doc }).shares[0].office_id, "CCIS");
  store.userId = colleague;
  assert.ok(store.fileFor(doc));
  store.userId = sender;
  assert.throws(() => store.fileFor(doc), /outside/);
});
test("expired login lockouts reset and disabled desktop users can return to sign-in", (t) => {
  const { store } = fixture(t);
  const uid = store.userId;
  store.logout();
  store.failures.set("dco@example.test", { count: 5, until: Date.now() - 1 });
  assert.throws(
    () => store.login({ email: "dco@example.test", password: "incorrect" }),
    /incorrect/,
  );
  assert.equal(store.failures.get("dco@example.test").count, 1);
  store.login({ email: "dco@example.test", password });
  store.run("UPDATE users SET active=0 WHERE id=?", uid);
  assert.equal(store.bootstrap().user, null);
  assert.equal(store.userId, null);
  store.logout();
});

test('legacy workspace upgrade preserves routing and makes a recovery snapshot',t=>{
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'bisu-migration-'));const workspace=path.join(root,'workspace');let store=new Store(workspace);
 store.setup({name:'DCO',email:'dco@example.test',password});const file=path.join(root,'old.txt');fs.writeFileSync(file,'Legacy record');const did=store.createDocument({title:'Legacy HR record',office_id:'HRM'},file);store.route({id:did,office_id:'CCIS'});store.close();
 const db=new DatabaseSync(path.join(workspace,'dms.sqlite'));db.exec('DROP TABLE document_shares; ALTER TABLE requests DROP COLUMN requester_office_id;');db.close();
 store=new Store(workspace);t.after(()=>store.close());assert.equal(store.one('PRAGMA integrity_check').integrity_check,'ok');assert.equal(store.one('SELECT COUNT(*) n FROM documents').n,1);assert.equal(store.one('SELECT office_id FROM document_shares WHERE document_id=?',did).office_id,'CCIS');assert.ok(fs.readdirSync(root).some(n=>n.startsWith('before-workflow-upgrade-')));
});

test("office administrators create auto-approved staff only in their own office", (t) => {
  const { store } = fixture(t);
  store.saveUser({
    name: "CCIS admin",
    email: "ccis-admin@example.test",
    password,
    role: "admin",
    office_id: "CCIS",
  });
  const otherStaff = store.saveUser({
    name: "HR staff",
    email: "hr-staff@example.test",
    password,
    role: "staff",
    office_id: "HRM",
  });
  store.logout();
  store.login({ email: "ccis-admin@example.test", password });
  const staffId = store.saveUser({
    name: "New staff",
    email: "new-staff@example.test",
    password,
    role: "staff",
    office_id: "HRM",
  });
  const created = store.one("SELECT * FROM users WHERE id=?", staffId);
  assert.equal(created.office_id, "CCIS");
  assert.equal(created.role, "staff");
  assert.equal(created.active, 1);
  assert.equal(created.approval_status, "approved");
  assert.deepEqual(
    store.state().users.map((u) => u.id),
    [staffId],
  );
  for (const role of ["admin", "super_admin"])
    assert.throws(
      () =>
        store.saveUser({
          name: "Escalation",
          email: `${role}@example.test`,
          password,
          role,
        }),
      /only create staff/,
    );
  assert.throws(
    () =>
      store.saveUser({
        id: otherStaff,
        name: "HR staff",
        email: "hr-staff@example.test",
        role: "staff",
        active: false,
      }),
    /your office/,
  );
  assert.throws(
    () =>
      store.saveUser({
        name: "Duplicate",
        email: "hr-staff@example.test",
        password,
        role: "staff",
      }),
    /already used/,
  );
  store.saveUser({
    id: staffId,
    name: "New staff",
    email: "new-staff@example.test",
    role: "staff",
    active: false,
  });
  assert.equal(store.one("SELECT active FROM users WHERE id=?", staffId).active, 0);
  store.logout();
  assert.throws(
    () => store.login({ email: "new-staff@example.test", password }),
    /disabled/,
  );
});

test("every accepted file type has an in-app preview; oversized files fall back", async (t) => {
  const { previewFile } = require("../electron/preview.cjs");
  const { main: makeOfficeFixtures } = require("./fixtures/make-office-fixtures.cjs");
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-preview-unit-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  await makeOfficeFixtures(dir);
  fs.copyFileSync(path.join(__dirname, "fixtures/preview.docx"), path.join(dir, "Memo.docx"));
  fs.writeFileSync(path.join(dir, "a.csv"), "x,y\n1,2\n");
  fs.writeFileSync(path.join(dir, "a.pdf"), "%PDF-1.4\n");
  const preview = (name, size) => {
    const file = path.join(dir, name);
    return previewFile({ path: file, original_name: name, size: size ?? fs.statSync(file).size });
  };
  assert.match((await preview("Faculty load.xlsx")).type, /spreadsheetml/);
  assert.match((await preview("Awareness week.pptx")).type, /presentationml/);
  assert.match((await preview("Memo.docx")).type, /wordprocessingml/);
  assert.equal((await preview("a.csv")).type, "text/csv");
  assert.equal((await preview("a.csv")).data, "x,y\n1,2\n");
  assert.equal((await preview("a.pdf")).type, "application/pdf");
  assert.equal((await preview("a.pdf", 61 * 1024 * 1024)).unsupported, true);
  assert.equal((await preview("Memo.docx", 26 * 1024 * 1024)).unsupported, true);
});

test("campus-wide templates: DCO-managed, visible to every office, filed under the filer's office", (t) => {
  const { store, root, file } = fixture(t);
  const blank = blankForm;
  const campus = store.saveTemplate(
    { name: "Leave application", campus_wide: true, office_id: "HRM", form_code: "F-ADF-HRM-015", keywords: "leave, vacation", retention_years: 7 },
    blank,
  );
  const hrOnly = store.saveTemplate({ name: "HR payroll", office_id: "HRM", form_code: "F-ADF-HRM-020", retention_years: 5 }, blankForm);
  const saved = store.one("SELECT * FROM templates WHERE id=?", campus);
  assert.equal(saved.campus_wide, 1);
  assert.equal(saved.office_id, "DCO");
  store.saveUser({ name: "CCIS staff", email: "ccis-staff@example.test", password, role: "staff", office_id: "CCIS" });
  store.logout();
  store.login({ email: "ccis-staff@example.test", password });
  // Visible to another office; office-specific templates stay private.
  const visible = store.state().templates.map((x) => x.id);
  assert.ok(visible.includes(campus));
  assert.ok(!visible.includes(hrOnly));
  // Filing with it goes to the filer's own office, with its retention.
  const did = store.createDocument({ title: "My leave", office_id: "CCIS", template_id: campus }, file);
  const doc = store.one("SELECT * FROM documents WHERE id=?", did);
  assert.equal(doc.office_id, "CCIS");
  assert.equal(doc.retention_date, dateAfter(doc.created_at, 7));
  assert.throws(
    () => store.createDocument({ title: "Payroll", office_id: "CCIS", template_id: hrOnly }, file),
    /belong to the selected office/,
  );
  // Preview/download and suggestions work for any office.
  assert.ok(store.templateFile(campus).path);
  assert.throws(() => store.templateFile(hrOnly), /outside your access/);
  const match = store.classify({ text: "Application for vacation leave" });
  assert.equal(match.template_id, campus);
  assert.equal(match.office_id, "CCIS");
  // Offices still cannot create or edit templates.
  assert.throws(() => store.saveTemplate({ name: "Mine", office_id: "CCIS", form_code: "X-1", retention_years: 1 }), /Officer/);
  // Once another office has used it, it cannot be narrowed to one office.
  store.logout();
  store.login({ email: "dco@example.test", password });
  assert.throws(
    () => store.saveTemplate({ id: campus, name: "Leave application", office_id: "HRM", campus_wide: false, form_code: "F-ADF-HRM-015", retention_years: 7 }),
    /must stay available to all offices/,
  );
  // An unused office template can be widened to all offices.
  store.saveTemplate({ id: hrOnly, name: "HR payroll", campus_wide: true, form_code: "F-ADF-HRM-020", retention_years: 5 });
  assert.equal(store.one("SELECT campus_wide FROM templates WHERE id=?", hrOnly).campus_wide, 1);
});
