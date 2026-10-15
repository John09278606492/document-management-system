const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { Store } = require("../electron/store.cjs");
const { Portal } = require("../electron/portal.cjs");
const password = "Portal-test-2026";
async function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-http-test-"));
  const store = new Store(path.join(root, "workspace"));
  store.setup({ name: "DCO", email: "dco@example.test", password });
  store.saveUser({
    name: "CCIS admin",
    email: "ccis@example.test",
    password,
    role: "admin",
    office_id: "CCIS",
  });
  store.saveUser({
    name: "HR admin",
    email: "hr@example.test",
    password,
    role: "admin",
    office_id: "HRM",
  });
  const portal = new Portal(() => store, path.join(__dirname, "../dist"), {
    host: "127.0.0.1",
    port: 0,
  });
  await portal.start();
  t.after(async () => {
    await portal.stop();
    store.close();
  });
  const base = `http://127.0.0.1:${portal.port}`;
  const client = () => {
    let cookie = "";
    return {
      async call(action, payload = {}) {
        const res = await fetch(base + "/api/call", {
          method: "POST",
          headers: {
            origin: base,
            "X-DMS-Request": "1",
            "Content-Type": "application/json",
            cookie,
          },
          body: JSON.stringify({ action, payload }),
        });
        if (res.headers.get("set-cookie"))
          cookie = res.headers.get("set-cookie").split(";")[0];
        return { ...(await res.json()), status: res.status };
      },
      async upload(name = "office-memo.txt", data = "Office memo content") {
        const res = await fetch(base + "/api/upload", {
          method: "POST",
          headers: {
            origin: base,
            "X-DMS-Request": "1",
            "X-File-Name": encodeURIComponent(name),
            cookie,
          },
          body: data,
        });
        return res.json();
      },
      get(url) {
        return fetch(base + url, { headers: { cookie } });
      },
    };
  };
  return { root, store, portal, base, client };
}
test("portal serves the real UI and blocks remote setup, unknown actions, and unauthenticated data", async (t) => {
  const { base, client } = await fixture(t);
  assert.equal((await fetch(base)).status, 200);
  const c = client();
  assert.equal((await c.call("state")).status, 401);
  assert.equal((await c.call("bootstrap")).value.user, null);
  await c.call("login", { email: "dco@example.test", password });
  assert.equal((await c.call("setup", {})).status, 403);
  assert.equal((await c.call("backup", {})).status, 403);
  assert.equal((await c.get("/api/file?id=missing")).status, 400);
  assert.equal((await fetch(base + "/electron/store.cjs")).status, 404);
});
test("cross-origin mutations and unrecognized Host values are rejected", async (t) => {
  const { base } = await fixture(t);
  const response = await fetch(base + "/api/call", {
    method: "POST",
    headers: {
      origin: "http://untrusted.example",
      "X-DMS-Request": "1",
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      action: "login",
      payload: { email: "dco@example.test", password },
    }),
  });
  assert.equal(response.status, 403);
  const badHost = await new Promise((resolve, reject) => {
    require("node:http")
      .get(base, { headers: { Host: "untrusted.example" } }, (res) => {
        res.resume();
        resolve(res.statusCode);
      })
      .on("error", reject);
  });
  assert.equal(badHost, 403);
});
test("two browser identities stay independent from each other and the desktop session", async (t) => {
  const { store, client } = await fixture(t);
  const desktopUser = store.userId;
  const ccis = client(),
    hr = client();
  const users = await Promise.all([
    ccis.call("login", { email: "ccis@example.test", password }),
    hr.call("login", { email: "hr@example.test", password }),
  ]);
  assert.ok(users.every((u) => u.ok));
  assert.equal(store.userId, desktopUser);
  const upload = await ccis.upload("Faculty memo.txt");
  assert.ok(upload.ok, upload.error);
  const stolen = await hr.call("createDocument", {
    title: "Stolen token",
    office_id: "HRM",
    fileToken: upload.value.token,
  });
  assert.equal(stolen.ok, false);
  const created = await ccis.call("createDocument", {
    title: "Faculty memo",
    office_id: "CCIS",
    fileToken: upload.value.token,
  });
  assert.ok(created.ok, created.error);
  const did = created.value;
  assert.equal(store.listDocuments().length, 1);
  assert.equal((await hr.call("state")).value.documents.length, 0);
  assert.equal((await hr.get("/api/file?id=" + did)).status, 400);
  const file = await ccis.get("/api/file?id=" + did);
  assert.equal(await file.text(), "Office memo content");
  assert.match(file.headers.get("content-disposition"), /Faculty%20memo.txt/);
  await ccis.call("route", { id: did, office_id: "HRM" });
  assert.equal((await hr.call("state")).value.documents.length, 1);
  assert.equal((await hr.get("/api/file?id=" + did)).status, 200);
  assert.ok(store.details({ id: did }).destination_opened_at);
  assert.equal(
    (await hr.call("setStatus", { id: did, status: "approved" })).ok,
    false,
  );
  await ccis.call("logout");
  assert.equal((await ccis.call("state")).status, 401);
  assert.equal((await hr.call("state")).ok, true);
  assert.equal(store.userId, desktopUser);
});
test("concurrent office filings get distinct control numbers; disabled accounts and server stop revoke access", async (t) => {
  const { store, portal, client } = await fixture(t);
  const a = client(),
    b = client();
  await Promise.all([
    a.call("login", { email: "ccis@example.test", password }),
    b.call("login", { email: "ccis@example.test", password }),
  ]);
  const [f1, f2] = await Promise.all([
    a.upload("one.txt"),
    b.upload("two.txt"),
  ]);
  const results = await Promise.all([
    a.call("createDocument", {
      title: "First",
      office_id: "CCIS",
      fileToken: f1.value.token,
    }),
    b.call("createDocument", {
      title: "Second",
      office_id: "CCIS",
      fileToken: f2.value.token,
    }),
  ]);
  assert.ok(results.every((r) => r.ok));
  const docs = store.listDocuments();
  assert.equal(new Set(docs.map((d) => d.code)).size, 2);
  const uid = store.one(
    "SELECT id FROM users WHERE email=?",
    "ccis@example.test",
  ).id;
  store.run("UPDATE users SET active=0 WHERE id=?", uid);
  assert.equal((await a.call("state")).status, 401);
  await portal.stop();
  assert.equal(portal.status().running, false);
  assert.equal(portal.sessions.size, 0);
});
test("invalid upload types are refused and workspace restore invalidates browser tokens", async (t) => {
  const { portal, client } = await fixture(t);
  const c = client();
  await c.call("login", { email: "ccis@example.test", password });
  assert.equal((await c.upload("unsafe.exe")).ok, false);
  assert.equal((await c.upload("../unsafe.txt")).ok, false);
  const upload = await c.upload();
  assert.ok(upload.ok);
  portal.invalidate();
  assert.equal((await c.call("state")).status, 401);
  assert.equal(portal.uploads.size, 0);
});

test("office registration requires DCO approval and cannot grant privileged access", async (t) => {
  const { store, client } = await fixture(t);
  const applicant = client();
  const identity = store.userId;
  assert.ok((await applicant.call("bootstrap")).value.offices.length);
  assert.equal(
    (
      await applicant.call("register", {
        name: "Applicant",
        email: "new@example.test",
        password,
        office_id: "invalid",
      })
    ).ok,
    false,
  );
  assert.equal(
    (
      await applicant.call("register", {
        name: "Applicant",
        email: "new@example.test",
        password,
        office_id: "CCIS",
        role: "super_admin",
        active: true,
      })
    ).ok,
    true,
  );
  const pending = store.one(
    "SELECT * FROM users WHERE email=?",
    "new@example.test",
  );
  assert.equal(pending.role, "admin");
  assert.equal(pending.active, 0);
  assert.equal(pending.approval_status, "pending");
  assert.equal(store.userId, identity);
  assert.equal((await applicant.call("state")).ok, false);
  assert.match(
    (await applicant.call("login", { email: pending.email, password })).error,
    /awaiting approval/,
  );
  assert.equal(
    (
      await applicant.call("register", {
        name: "Duplicate",
        email: pending.email,
        password,
        office_id: "HRM",
      })
    ).ok,
    false,
  );
  const office = client();
  await office.call("login", { email: "ccis@example.test", password });
  assert.equal(
    (
      await office.call("reviewRegistration", {
        id: pending.id,
        decision: "approved",
      })
    ).ok,
    false,
  );
  assert.throws(
    () => store.saveUser({ ...pending, active: true }),
    /Review this registration/,
  );
  store.reviewRegistration({ id: pending.id, decision: "approved" });
  assert.equal(
    (await applicant.call("login", { email: pending.email, password })).ok,
    true,
  );
  const state = (await applicant.call("state")).value;
  assert.equal(state.user.office_id, "CCIS");
  assert.equal(state.user.role, "admin");
  assert.equal(state.users.length, 0);
  assert.throws(
    () => store.reviewRegistration({ id: pending.id, decision: "rejected" }),
    /no longer pending/,
  );
  const rejected = client();
  await rejected.call("register", {
    name: "Rejected",
    email: "rejected@example.test",
    password,
    office_id: "HRM",
  });
  const rejectId = store.one(
    "SELECT id FROM users WHERE email='rejected@example.test'",
  ).id;
  store.reviewRegistration({ id: rejectId, decision: "rejected" });
  assert.match(
    (await rejected.call("login", { email: "rejected@example.test", password }))
      .error,
    /not approved/,
  );
  assert.ok(
    store.one("SELECT id FROM audit WHERE action='Registration approved'"),
  );
});

test("template previews are scoped, return original Word files, and template edits remain usable", async (t) => {
  const { store, client } = await fixture(t);
  const id = store.saveTemplate(
    {
      name: "Office form",
      office_id: "CCIS",
      form_code: "CCIS-PREVIEW",
      retention_years: 5,
    },
    path.join(__dirname, "fixtures/preview.docx"),
  );
  store.saveTemplate({
    id,
    name: "Updated form",
    office_id: "CCIS",
    form_code: "CCIS-PREVIEW",
    retention_years: 5,
  });
  const ccis = client();
  await ccis.call("login", { email: "ccis@example.test", password });
  const result = await ccis.call("previewTemplate", { id });
  assert.equal(result.ok, true);
  assert.equal(
    result.value.type,
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  );
  assert.deepEqual(
    Buffer.from(result.value.data, "base64"),
    fs.readFileSync(path.join(__dirname, "fixtures/preview.docx")),
  );
  const hr = client();
  await hr.call("login", { email: "hr@example.test", password });
  assert.equal((await hr.call("previewTemplate", { id })).ok, false);
  assert.equal((await client().call("previewTemplate", { id })).ok, false);
});
test("live event stream announces changes without a browser refresh", async (t) => {
  const { store, client } = await fixture(t);
  const c = client();
  await c.call("login", { email: "ccis@example.test", password });
  const response = await c.get("/api/events");
  assert.match(response.headers.get("content-type"), /event-stream/);
  const reader = response.body.getReader();
  t.after(() => reader.cancel());
  const first = new TextDecoder().decode((await reader.read()).value);
  assert.match(first, /data:/);
  store.audit("Live update test", "Office change");
  const next = await Promise.race([
    reader.read(),
    new Promise((_, reject) => {
      const timer = setTimeout(() => reject(Error("No live update")), 4000);
      timer.unref();
    }),
  ]);
  assert.match(new TextDecoder().decode(next.value), /data:/);
});

test("chunked uploads without content-length are accepted and bounded by streamed size", async (t) => {
  const { base, client } = await fixture(t);
  const login = await fetch(base + "/api/call", {
    method: "POST",
    headers: {
      origin: base,
      "X-DMS-Request": "1",
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      action: "login",
      payload: { email: "ccis@example.test", password },
    }),
  });
  const cookie = login.headers.get("set-cookie").split(";")[0];
  await login.json();
  const result = await new Promise((resolve, reject) => {
    const req = require("node:http").request(
      base + "/api/upload",
      {
        method: "POST",
        headers: {
          origin: base,
          cookie,
          "X-DMS-Request": "1",
          "X-File-Name": "chunked.txt",
          "Content-Type": "application/octet-stream",
        },
      },
      (res) => {
        let body = "";
        res.on("data", (chunk) => (body += chunk));
        res.on("end", () => resolve(JSON.parse(body)));
      },
    );
    req.on("error", reject);
    req.write("Office upload ");
    req.end("over local network");
  });
  assert.equal(result.ok, true);
  assert.equal(result.value.name, "chunked.txt");
  assert.equal(result.value.size, 32);
});

test("Office previews send the original file for in-app rendering, never extracted text", async () => {
  const { previewFile } = require("../electron/preview.cjs");
  for (const ext of ["docx", "xlsx", "pptx"]) {
    const file = path.join(__dirname, "fixtures", "preview." + ext);
    const result = await previewFile({
      path: file,
      original_name: "preview." + ext,
      size: fs.statSync(file).size,
    });
    assert.ok(!result.unsupported, ext);
    assert.match(result.type, /openxmlformats/);
    assert.deepEqual(
      Buffer.from(result.data, "base64"),
      fs.readFileSync(file),
      `${ext} preview must be the original file bytes`,
    );
  }
});

test("office administrators request directly from another office and receive its fulfillment", async (t) => {
  const { store, client, root } = await fixture(t);
  const thirdId = store.saveUser({
    name: "Finance admin",
    email: "fin@example.test",
    password,
    role: "admin",
    office_id: "FIN",
  });
  const ccis = client(),
    hr = client(),
    fin = client();
  await ccis.call("login", { email: "ccis@example.test", password });
  await hr.call("login", { email: "hr@example.test", password });
  await fin.call("login", { email: "fin@example.test", password });
  assert.equal(
    (
      await ccis.call("createRequest", {
        title: "Missing recipient",
        description: "Need a report",
      })
    ).ok,
    false,
  );
  assert.equal(
    (
      await ccis.call("createRequest", {
        title: "Invalid recipient",
        description: "Need a report",
        target_office_id: "INVALID",
      })
    ).ok,
    false,
  );
  const created = await ccis.call("createRequest", {
    title: "CCIS asks HR for a report",
    description: "Please provide the office report.",
    target_office_id: "HRM",
  });
  assert.equal(created.ok, true);
  const received = (await hr.call("state")).value.requests[0];
  assert.equal(received.target_office_id, "HRM");
  assert.equal(received.requester_name, "CCIS Admin"); // names are formatted
  assert.equal((await ccis.call("state")).value.requests[0].id, received.id);
  assert.equal((await fin.call("state")).value.requests.length, 0);
  assert.equal(store.state().requests[0].id, received.id);
  const file = path.join(root, "hr-report.txt");
  fs.writeFileSync(file, "HR report for CCIS");
  const did = store.createDocument(
    { title: "HR report", office_id: "HRM" },
    file,
  );
  assert.equal((await ccis.call("details", { id: did })).ok, false);
  assert.equal(
    (await fin.call("fulfillRequest", { id: received.id, document_id: did }))
      .ok,
    false,
  );
  assert.equal(
    (await ccis.call("fulfillRequest", { id: received.id, document_id: did }))
      .ok,
    false,
  );
  assert.equal(
    (await hr.call("fulfillRequest", { id: received.id, document_id: did })).ok,
    true,
  );
  assert.equal(
    (await ccis.call("state")).value.requests[0].status,
    "fulfilled",
  );
  assert.equal((await ccis.call("details", { id: did })).ok, true);
  assert.equal((await fin.call("details", { id: did })).ok, false);
  assert.equal(
    (await hr.call("fulfillRequest", { id: received.id, document_id: did })).ok,
    false,
  );
});
test("phone uploads are read before filing without using up the upload", async (t) => {
  const { store, client } = await fixture(t);
  const ccis = client(),
    hr = client();
  await ccis.call("login", { email: "ccis@example.test", password });
  await hr.call("login", { email: "hr@example.test", password });
  const memo = [
    "BOHOL ISLAND STATE UNIVERSITY",
    "College of Computing and Information Sciences",
    "FACULTY LOAD",
    "F-AQA-INS-006 | Rev. 2 | 07/01/24 | Page 1 of 1",
  ].join("\n");
  const upload = await ccis.upload("faculty-load.txt", memo);
  assert.ok(upload.ok, upload.error);
  const token = upload.value.token;
  // Another session cannot read someone else's upload.
  assert.equal((await hr.call("analyzeFile", { fileToken: token })).ok, false);
  const read = await ccis.call("analyzeFile", { fileToken: token });
  assert.ok(read.ok, read.error);
  assert.equal(read.value.code.code, "F-AQA-INS-006");
  assert.equal(read.value.code.revisionStatus, "current");
  assert.equal(read.value.office, null); // office staff file under their own office
  // The same upload can still be filed afterwards, then it is consumed.
  const created = await ccis.call("createDocument", {
    title: "Faculty load",
    office_id: "CCIS",
    fileToken: token,
  });
  assert.ok(created.ok, created.error);
  assert.equal((await ccis.call("analyzeFile", { fileToken: token })).ok, false);
  await store.indexBacklog();
  const found = await ccis.call("searchContent", { query: "faculty load" });
  assert.deepEqual(found.value.map((h) => h.document_id), [created.value]);
  assert.deepEqual((await hr.call("searchContent", { query: "faculty load" })).value, []);
  const official = await hr.call("officialForms");
  assert.ok(official.value.forms.length > 600);
  assert.equal((await hr.call("adoptOfficialForm", { code: "F-AQA-INS-006" })).ok, false);
});
test("bulk blank-form import from a browser: uploaded files are read, reviewed and applied", async (t) => {
  const { store, client } = await fixture(t);
  const forms = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-portal-forms-"));
  t.after(() => fs.rmSync(forms, { recursive: true, force: true }));
  await require("./fixtures/make-form-fixtures.cjs").main(forms);
  const dco = client();
  const ccis = client();
  await dco.call("login", { email: "dco@example.test", password });
  await ccis.call("login", { email: "ccis@example.test", password });
  const upload = async (c, name) => c.upload(name, fs.readFileSync(path.join(forms, name)));
  const tokens = [];
  for (const name of ["Faculty Load.docx", "Clearance request.docx", "Plain letter.docx"])
    tokens.push((await upload(dco, name)).value.token);
  // Only the DCO, and only with its own uploads.
  assert.equal((await ccis.call("importUploadedForms", { tokens })).ok, false);
  const mine = (await upload(ccis, "Faculty Load.docx")).value.token;
  assert.equal((await dco.call("importUploadedForms", { tokens: [mine] })).ok, false);
  const plan = await dco.call("importUploadedForms", { tokens });
  assert.ok(plan.ok, plan.error);
  assert.equal(plan.value.folder, "3 uploaded files");
  assert.ok(plan.value.rows.every((r) => r.path === undefined), "paths stay on the server");
  const row = (name) => plan.value.rows.find((r) => r.name === name);
  assert.equal(row("Clearance request.docx").newForm, true);
  assert.equal(row("Plain letter.docx").action, "skip");
  assert.equal((await dco.call("applyUploadedForms", { token: "wrong", ids: [0] })).ok, false);
  const applied = await dco.call("applyUploadedForms", {
    token: plan.value.token,
    ids: plan.value.rows.filter((r) => r.selected).map((r) => r.id),
  });
  assert.ok(applied.ok, applied.error);
  assert.deepEqual(applied.value.map((r) => r.action), ["created", "created"]);
  assert.ok(store.templateForCode("F-AQA-QAS-123").file_id);
  // Uploads are discarded and the plan cannot be applied twice.
  assert.equal((await dco.call("applyUploadedForms", { token: plan.value.token, ids: [0] })).ok, false);
  // Adding an official form as a template from a browser needs its blank form.
  assert.equal((await dco.call("adoptOfficialForm", { code: "F-AQA-INS-016" })).ok, false);
  const hte = (await upload(dco, "HTE Feedback.docx")).value.token;
  const adopted = await dco.call("adoptOfficialForm", { code: "F-AQA-INS-016", fileToken: hte });
  assert.ok(adopted.ok, adopted.error);
});
test("uploaded files can be previewed before saving, only by the uploader", async (t) => {
  const { client } = await fixture(t);
  const ccis = client(),
    hr = client();
  await ccis.call("login", { email: "ccis@example.test", password });
  await hr.call("login", { email: "hr@example.test", password });
  const upload = await ccis.upload("Draft memo.txt", "Draft memo before filing");
  const url = "/api/pending?" + new URLSearchParams({ token: upload.value.token });
  const mine = await ccis.get(url);
  assert.equal(mine.status, 200);
  assert.equal(await mine.text(), "Draft memo before filing");
  assert.equal((await hr.get(url)).status, 400);
  assert.equal((await ccis.get("/api/pending?token=missing")).status, 400);
  // Previewing does not use up the upload: it can still be filed.
  const filed = await ccis.call("createDocument", { title: "Draft memo", office_id: "CCIS", fileToken: upload.value.token });
  assert.ok(filed.ok, filed.error);
  assert.equal((await ccis.get(url)).status, 400);
});
test("phone scan hand-off: a QR link lets a phone send one scan to the computer's form", async (t) => {
  const { store, portal, base, client } = await fixture(t);
  const laptop = client(),
    other = client();
  await laptop.call("login", { email: "ccis@example.test", password });
  await other.call("login", { email: "hr@example.test", password });
  const created = await laptop.call("createScanHandoff", { label: "Request Slip" });
  assert.ok(created.ok, created.error);
  const { token, url } = created.value;
  assert.match(url, new RegExp(`/\?scan=${token}$`));
  // The phone has no session: only the hand-off token.
  const phone = (pathname, init = {}) =>
    fetch(base + pathname, { ...init, headers: { origin: base, "X-DMS-Request": "1", ...(init.headers || {}) } });
  const info = await (await phone("/api/handoff?" + new URLSearchParams({ token }))).json();
  assert.deepEqual([info.ok, info.value.label, info.value.name, info.value.sent], [true, "Request Slip", "CCIS Admin", false]);
  assert.equal((await laptop.call("scanHandoffStatus", { token })).value.status, "opened");
  assert.equal((await other.call("scanHandoffStatus", { token })).ok, false, "only the computer that showed the code");
  assert.equal((await (await phone("/api/handoff?token=wrong")).json()).ok, false);
  const send = (body) =>
    phone("/api/upload", { method: "POST", headers: { "X-File-Name": "Request slip.pdf", "X-DMS-Handoff": token }, body });
  const sent = await (await send("%PDF-1.4 scanned")).json();
  assert.ok(sent.ok, sent.error);
  // One scan per code.
  assert.equal((await (await send("%PDF-1.4 again")).json()).ok, false);
  // Without a hand-off token, an upload needs a session.
  const anonymous = await (await phone("/api/upload", { method: "POST", headers: { "X-File-Name": "x.pdf" }, body: "x" })).json();
  assert.equal(anonymous.ok, false);
  const status = (await laptop.call("scanHandoffStatus", { token })).value;
  assert.deepEqual([status.status, status.file.name], ["ready", "Request slip.pdf"]);
  // The scan is the computer's chosen file: preview it, then file it.
  const preview = await laptop.get("/api/pending?" + new URLSearchParams({ token: status.file.token }));
  assert.equal(await preview.text(), "%PDF-1.4 scanned");
  const filed = await laptop.call("createDocument", { title: "Request slip", office_id: "CCIS", fileToken: status.file.token });
  assert.ok(filed.ok, filed.error);
  assert.equal(store.fileFor(filed.value).original_name, "Request slip.pdf");
  // The desktop app's hand-offs keep their file for the desktop.
  const desk = portal.createHandoff({ owner: "desktop", userId: store.userId, label: "Desktop" });
  const deskSent = await (await phone("/api/upload", { method: "POST", headers: { "X-File-Name": "Desk.pdf", "X-DMS-Handoff": desk.token }, body: "%PDF desk" })).json();
  assert.ok(deskSent.ok, deskSent.error);
  portal.sweep();
  const deskStatus = portal.handoffStatus(desk.token, "desktop");
  assert.equal(fs.readFileSync(deskStatus.path, "utf8"), "%PDF desk");
  assert.throws(() => portal.handoffStatus(desk.token, "someone-else"), /expired/);
});
