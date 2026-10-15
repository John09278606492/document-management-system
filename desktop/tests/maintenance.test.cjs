const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { Store } = require("../electron/store.cjs");
const { lastSlot, SCHEDULED_PREFIX } = require("../electron/maintenance.cjs");
const password = "Maintenance-test-42";

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-maint-"));
  const store = new Store(path.join(root, "workspace"));
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.setup({ name: "DCO", email: "dco@example.test", password });
  const file = path.join(root, "memo.txt");
  fs.writeFileSync(file, "Maintenance fixture.");
  const backups = path.join(root, "backups");
  fs.mkdirSync(backups);
  return { store, root, file, backups };
}
const local = (y, mo, d, h, mi) => new Date(y, mo - 1, d, h, mi);

test("schedule slots: daily and weekly, at the chosen local time", () => {
  const daily = { frequency: "daily", time: "18:00", weekday: 5 };
  assert.deepEqual(
    lastSlot(daily, local(2026, 10, 6, 10, 0)),
    local(2026, 10, 5, 18, 0),
  );
  assert.deepEqual(
    lastSlot(daily, local(2026, 10, 6, 18, 0)),
    local(2026, 10, 6, 18, 0),
  );
  const weekly = { frequency: "weekly", time: "08:30", weekday: 5 }; // Friday
  // Tuesday Oct 6, 2026 -> previous Friday Oct 2.
  assert.deepEqual(
    lastSlot(weekly, local(2026, 10, 6, 12, 0)),
    local(2026, 10, 2, 8, 30),
  );
  assert.deepEqual(
    lastSlot(weekly, local(2026, 10, 9, 9, 0)),
    local(2026, 10, 9, 8, 30),
  );
});

test("scheduled backups: due times, catch-up, pruning only scheduled folders", async (t) => {
  const { store, backups } = fixture(t);
  assert.throws(
    () =>
      store.saveBackupSchedule({
        enabled: true,
        frequency: "daily",
        time: "18:00",
        weekday: 5,
        keep: 2,
      }),
    /Choose a folder/,
  );
  store.setBackupFolder(backups);
  assert.throws(
    () => store.setBackupFolder(path.join(store.root, "files")),
    /outside the managed workspace/,
  );
  store.saveBackupSchedule({
    enabled: true,
    frequency: "daily",
    time: "18:00",
    weekday: 5,
    keep: 2,
  });
  // Enabling does not trigger a backup for a slot that already passed.
  store.setSetting("backup_since", local(2026, 10, 6, 10, 0).toISOString());
  assert.equal(store.backupDue(local(2026, 10, 6, 17, 59)), false);
  assert.equal(store.backupDue(local(2026, 10, 6, 18, 1)), true);

  const manual = store.backup(backups); // a manual backup must survive pruning
  for (const day of [6, 7, 8]) {
    const at = local(2026, 10, day, 18, 5);
    assert.ok(await store.runScheduledBackup({ at }));
    assert.equal(store.backupDue(local(2026, 10, day, 23, 0)), false);
  }
  // PC was off on the 9th at 18:00: caught up at the next check.
  assert.equal(store.backupDue(local(2026, 10, 10, 9, 0)), true);
  const scheduled = fs
    .readdirSync(backups)
    .filter((n) => n.startsWith(SCHEDULED_PREFIX));
  assert.equal(
    scheduled.length,
    2,
    "keeps only the newest 2 scheduled backups",
  );
  assert.ok(fs.existsSync(manual), "manual backups are never pruned");
  for (const name of scheduled)
    assert.ok(fs.existsSync(path.join(backups, name, "manifest.json")));
  assert.equal(store.scheduleStatus().lastError, "");
});

test("scheduled backup failure is recorded and retried at most hourly", async (t) => {
  const { store, backups } = fixture(t);
  store.setBackupFolder(backups);
  store.saveBackupSchedule({
    enabled: true,
    frequency: "daily",
    time: "08:00",
    weekday: 1,
    keep: 3,
  });
  store.setSetting("backup_since", local(2026, 10, 1, 0, 0).toISOString());
  fs.rmSync(backups, { recursive: true }); // external drive unplugged
  await assert.rejects(
    store.runScheduledBackup({ at: local(2026, 10, 6, 8, 5) }),
    /not available/,
  );
  assert.match(store.scheduleStatus().lastError, /not available/);
  assert.equal(store.backupDue(local(2026, 10, 6, 8, 30)), false);
  assert.equal(store.backupDue(local(2026, 10, 6, 9, 10)), true);
  fs.mkdirSync(backups);
  assert.ok(await store.runScheduledBackup({ at: local(2026, 10, 6, 9, 10) }));
  assert.equal(store.scheduleStatus().lastError, "");
});

test("storage usage reports the workspace and the drive; uploads stop when the drive is full", (t) => {
  const { store, file } = fixture(t);
  store.createDocument({ title: "Memo", office_id: "HRM" }, file);
  const usage = store.storageUsage();
  assert.ok(usage.files > 0 && usage.database > 0);
  assert.ok(
    usage.drive.total > usage.drive.free &&
      ["ok", "warning", "critical"].includes(usage.drive.level),
  );
  assert.ok(store.state().storage.drive.percent > 0);
  assert.throws(() => store.ensureSpaceFor(usage.drive.free), /almost full/);
});

test("archive clean-up: only long-archived documents, DELETE confirmation, files removed, history kept", (t) => {
  const { store, file, root } = fixture(t);
  const old = store.createDocument(
    { title: "Old memo", office_id: "HRM" },
    file,
  );
  const second = path.join(root, "v2.txt");
  fs.writeFileSync(second, "Version two.");
  store.addRevision({ id: old, note: "Update" }, second);
  const recent = store.createDocument(
    { title: "Recent memo", office_id: "HRM" },
    file,
  );
  const active = store.createDocument(
    { title: "Active memo", office_id: "HRM" },
    file,
  );
  store.route({ id: old, office_id: "CCIS" });
  store.createRequest({
    title: "Need memo",
    description: "Send it",
    target_office_id: "HRM",
  });
  const request = store.one(
    "SELECT id FROM requests WHERE title='Need memo'",
  ).id;
  store.fulfillRequest({ id: request, document_id: old });
  for (const id of [old, recent]) store.setStatus({ id, status: "archived" });
  assert.ok(
    store.one("SELECT archived_at FROM documents WHERE id=?", old).archived_at,
  );
  // Archived six years ago vs. one year ago.
  const years = (n) =>
    new Date(Date.now() - n * 365.25 * 86400000).toISOString();
  store.run("UPDATE documents SET archived_at=? WHERE id=?", years(6), old);
  store.run("UPDATE documents SET archived_at=? WHERE id=?", years(1), recent);

  assert.deepEqual(
    store.purgeCandidates().map((d) => d.id),
    [old],
  );
  assert.equal(store.state().maintenance.cleanup.eligible, 1);
  store.saveCleanupPolicy({ amount: 6, unit: "months" });
  assert.deepEqual(
    store
      .purgeCandidates()
      .map((d) => d.id)
      .sort(),
    [old, recent].sort(),
  );
  store.saveCleanupPolicy({ amount: 5, unit: "years" });

  const files = store.all(
    "SELECT f.stored_name FROM revisions r JOIN files f ON f.id=r.file_id WHERE r.document_id=?",
    old,
  );
  assert.equal(files.length, 2);
  assert.throws(
    () => store.purgeDocuments({ ids: [old], confirm: "delete" }),
    /Type DELETE/,
  );
  assert.throws(
    () => store.purgeDocuments({ ids: [old, recent], confirm: "DELETE" }),
    /no longer eligible/,
  );
  assert.throws(
    () => store.purgeDocuments({ ids: [active], confirm: "DELETE" }),
    /no longer eligible/,
  );

  const result = store.purgeDocuments({ ids: [old], confirm: "DELETE" });
  assert.equal(result.deleted, 1);
  assert.ok(result.bytes > 0);
  assert.equal(
    store.one("SELECT id FROM documents WHERE id=?", old),
    undefined,
  );
  assert.equal(
    store.one("SELECT COUNT(*) n FROM revisions WHERE document_id=?", old).n,
    0,
  );
  assert.equal(
    store.one("SELECT COUNT(*) n FROM document_shares WHERE document_id=?", old)
      .n,
    0,
  );
  assert.equal(
    store.one("SELECT document_id FROM requests WHERE id=?", request)
      .document_id,
    null,
  );
  for (const f of files)
    assert.ok(!fs.existsSync(path.join(store.root, "files", f.stored_name)));
  assert.match(
    store.one(
      "SELECT detail FROM audit WHERE action='Document permanently deleted'",
    ).detail,
    /Old memo/,
  );
  // Untouched: newer archive and active records.
  assert.ok(store.one("SELECT id FROM documents WHERE id=?", recent));
  assert.ok(store.one("SELECT id FROM documents WHERE id=?", active));

  // Only the DCO may do any of this.
  store.saveUser({
    name: "HR admin",
    email: "hr@example.test",
    password,
    role: "admin",
    office_id: "HRM",
  });
  store.logout();
  store.login({ email: "hr@example.test", password });
  assert.throws(() => store.purgeCandidates(), /Officer/);
  assert.throws(
    () => store.purgeDocuments({ ids: [recent], confirm: "DELETE" }),
    /Officer/,
  );
  assert.throws(
    () => store.saveCleanupPolicy({ amount: 1, unit: "years" }),
    /Officer/,
  );
  assert.equal(store.state().maintenance, null);
  assert.ok(
    store.state().storage.drive,
    "everyone sees the drive level for warnings",
  );
});
