// Revision requests: "Needs revision" lists what to revise (with places on
// the document), the uploader marks fixes in a new revision, the reviewer
// accepts or reopens them, and approval closes the round.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { Store } = require("../electron/store.cjs");
const password = "Review-test-42";

function workspace(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-review-"));
  const store = new Store(path.join(root, "workspace"));
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.setup({ name: "DCO", email: "dco@example.test", password });
  store.saveUser({ name: "CCIS staff", email: "staff@example.test", password, role: "staff", office_id: "CCIS" });
  store.saveUser({ name: "CCIS admin", email: "admin@example.test", password, role: "admin", office_id: "CCIS" });
  store.saveUser({ name: "HR admin", email: "hr@example.test", password, role: "admin", office_id: "HRM" });
  const file = (name, text) => {
    const p = path.join(root, name);
    fs.writeFileSync(p, text);
    return p;
  };
  return { store, file };
}
const as = (store, email) => {
  store.logout();
  store.login({ email, password });
};

test("needs revision always says what to revise, and where", async (t) => {
  const { store, file } = workspace(t);
  as(store, "staff@example.test");
  const did = store.createDocument({ title: "Faculty load", office_id: "CCIS" }, file("load-v1.txt", "first draft"));

  as(store, "admin@example.test");
  assert.throws(() => store.setStatus({ id: did, status: "rejected" }), /Say what needs to be revised/);
  assert.throws(() => store.requestRevision({ id: did, items: [] }), /Add at least one change/);
  assert.throws(() => store.requestRevision({ id: did, items: [{ page: 1, x: 0.1, y: 0.1, w: 0.2, h: 0.05, text: "  " }] }), /Describe what needs to be revised/);
  store.requestRevision({
    id: did,
    items: [
      { text: "Correct the total units", page: 2, x: 0.1, y: 0.62, w: 0.35, h: 0.04 },
      { text: "Add the dean's signature", location: "Signature block" },
      { text: "Out-of-range box is clamped", page: 1, x: -1, y: 0.5, w: 5, h: 0.1 },
    ],
  });
  const d = store.details({ id: did });
  assert.equal(d.status, "rejected");
  const items = d.revisionItems;
  assert.deepEqual(items.map((i) => [i.number, i.status, i.page, i.location]), [
    [1, "open", 2, null],
    [2, "open", null, "Signature block"],
    [3, "open", 1, null],
  ]);
  assert.deepEqual([items[0].x, items[0].w], [0.1, 0.35]);
  assert.deepEqual([items[2].x, items[2].w], [0, 1]);
  assert.equal(items[0].reviewed_version, 1);
  assert.equal(store.listDocuments().find((x) => x.id === did).open_changes, 3);
  assert.ok(d.history.some((h) => h.action === "Revision requested" && /v1 · 3 changes requested/.test(h.detail)));

  // Staff cannot send back for revision; another office cannot either.
  as(store, "staff@example.test");
  assert.throws(() => store.requestRevision({ id: did, items: [{ text: "x" }] }), /administrator/);
  as(store, "hr@example.test");
  assert.throws(() => store.requestRevision({ id: did, items: [{ text: "x" }] }), /outside|access/);

  // The uploader fixes two of them in a new revision.
  as(store, "staff@example.test");
  await store.fileWithChecks(
    "addRevision",
    { id: did, note: "Fixed totals and signature", resolved: [{ id: items[0].id, note: "Total is now 24 units" }, { id: items[1].id }, { id: "not-an-item" }] },
    file("load-v2.txt", "second draft"),
    "load-v2.txt",
  );
  let after = store.details({ id: did });
  assert.equal(after.status, "pending");
  const byNumber = (n) => after.revisionItems.find((i) => i.number === n);
  assert.deepEqual([byNumber(1).status, byNumber(1).resolution, byNumber(1).resolved_version, byNumber(1).resolver], ["resolved", "Total is now 24 units", 2, "CCIS Staff"]);
  assert.equal(byNumber(2).status, "resolved");
  assert.equal(byNumber(3).status, "open");
  assert.ok(after.history.some((h) => h.action === "Revision changes addressed" && /v2 · #1, #2/.test(h.detail)));

  // The reviewer reopens #2 (not fixed), accepts #1, and adds a new change.
  as(store, "admin@example.test");
  store.requestRevision({ id: did, items: [{ text: "Use the 2026 calendar", page: 1, x: 0.2, y: 0.2, w: 0.3, h: 0.05 }], reopen: [byNumber(2).id] });
  after = store.details({ id: did });
  assert.deepEqual(after.revisionItems.map((i) => [i.number, i.status, i.round]), [
    [1, "accepted", 1],
    [2, "open", 1],
    [3, "open", 1],
    [4, "open", 2],
  ]);
  assert.equal(after.revisionItems.find((i) => i.number === 2).reopened, 1);
  assert.equal(after.revisionItems.find((i) => i.number === 4).reviewed_version, 2);

  // Approval closes the round: fixes accepted, the rest closed.
  as(store, "staff@example.test");
  await store.fileWithChecks("addRevision", { id: did, note: "Calendar updated", resolved: [{ id: after.revisionItems[3].id, note: "Done" }] }, file("load-v3.txt", "third"), "load-v3.txt");
  as(store, "admin@example.test");
  store.setStatus({ id: did, status: "approved" });
  const closed = store.details({ id: did }).revisionItems;
  assert.deepEqual(closed.map((i) => i.status), ["accepted", "waived", "waived", "accepted"]);
  assert.ok(closed.every((i) => i.closed_at));
  assert.equal(store.listDocuments().find((x) => x.id === did).open_changes, 0);
});

test("permanent deletion removes requested changes", async (t) => {
  const { store, file } = workspace(t);
  const did = store.createDocument({ title: "Old memo", office_id: "CCIS" }, file("memo.txt", "memo"));
  store.requestRevision({ id: did, items: [{ text: "Fix the date" }] });
  store.setStatus({ id: did, status: "archived" });
  store.run("UPDATE documents SET archived_at=? WHERE id=?", new Date(Date.now() - 6 * 365.25 * 86400000).toISOString(), did);
  store.purgeDocuments({ ids: [did], confirm: "DELETE" });
  assert.equal(store.one("SELECT COUNT(*) n FROM revision_items").n, 0);
});
