const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { SavedAccounts } = require("../electron/saved-accounts.cjs");

// Stand-in for Electron safeStorage: reversible, but never plaintext.
const fakeSafeStorage = (available = true) => ({
  isEncryptionAvailable: () => available,
  encryptString: (s) => Buffer.from(`enc:${Buffer.from(s).toString("hex")}`),
  decryptString: (b) =>
    Buffer.from(b.toString().replace(/^enc:/, ""), "hex").toString(),
});
function fixture(t, storage = fakeSafeStorage()) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-saved-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, "saved-accounts.json");
  return { file, saved: new SavedAccounts(file, storage) };
}

test("remembers accounts with encrypted passwords and never lists them", (t) => {
  const { file, saved } = fixture(t);
  saved.remember({ email: "ana@bisu.edu.ph", name: "Ana", role: "staff", password: "Secret-pass-1" });
  saved.remember({ email: "ben@bisu.edu.ph", name: "Ben", role: "admin", password: "Other-pass-22" });
  assert.ok(!fs.readFileSync(file, "utf8").includes("Secret-pass-1"));
  const list = saved.list();
  assert.deepEqual(list.map((a) => a.email), ["ben@bisu.edu.ph", "ana@bisu.edu.ph"]);
  assert.ok(list.every((a) => a.hasPassword && !("secret" in a) && !("password" in a)));
  assert.equal(saved.password("ANA@bisu.edu.ph"), "Secret-pass-1");
  // Signing in again moves the account to the top and updates its password.
  saved.remember({ email: "ana@bisu.edu.ph", name: "Ana", password: "Changed-pass-3" });
  assert.equal(saved.list()[0].email, "ana@bisu.edu.ph");
  assert.equal(saved.password("ana@bisu.edu.ph"), "Changed-pass-3");
  assert.equal(saved.list().length, 2);
});

test("password changes only update accounts that already have a saved password", (t) => {
  const { saved } = fixture(t);
  assert.equal(saved.remember({ email: "a@x.test", password: "New-pass-123", onlyIfSaved: true }), false);
  assert.equal(saved.list().length, 0);
  saved.remember({ email: "a@x.test", name: "A", password: "Old-pass-123" });
  assert.equal(saved.remember({ email: "a@x.test", name: "A", password: "New-pass-123", onlyIfSaved: true }), true);
  assert.equal(saved.password("a@x.test"), "New-pass-123");
});

test("forgetting removes an account or just its password; list is capped", (t) => {
  const { saved } = fixture(t);
  for (let i = 0; i < 10; i++)
    saved.remember({ email: `u${i}@x.test`, name: `U${i}`, password: "Some-pass-123" });
  assert.equal(saved.list().length, 8);
  saved.forgetPassword("u9@x.test");
  assert.equal(saved.list()[0].hasPassword, false);
  assert.equal(saved.password("u9@x.test"), "");
  saved.forget("u9@x.test");
  assert.ok(!saved.list().some((a) => a.email === "u9@x.test"));
});

test("without OS encryption only the name and email are remembered", (t) => {
  const { file, saved } = fixture(t, fakeSafeStorage(false));
  saved.remember({ email: "a@x.test", name: "A", password: "Plain-pass-123" });
  assert.ok(!fs.readFileSync(file, "utf8").includes("Plain-pass-123"));
  assert.equal(saved.list()[0].hasPassword, false);
  assert.equal(saved.password("a@x.test"), "");
});

test("a damaged saved-accounts file is treated as empty", (t) => {
  const { file, saved } = fixture(t);
  fs.writeFileSync(file, "{not json");
  assert.deepEqual(saved.list(), []);
  saved.remember({ email: "a@x.test", name: "A", password: "Some-pass-123" });
  assert.equal(saved.list().length, 1);
});
