// End-to-end check of saved sign-ins, in a disposable workspace:
// desktop (Windows-encrypted password, tap to fill, stale password after
// an admin reset, untick to forget) and the office portal (name/email
// only in the browser, never the password).
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-remember-"));
const profile = path.join(root, "profile");
const password = "Remember-check-2026";
const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
const staffId = store.saveUser({
  name: "CCIS staff member",
  email: "staff@example.test",
  password,
  role: "staff",
  office_id: "CCIS",
});
store.close();
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
const savedFile = path.join(profile, "saved-accounts.json");

async function signIn(page, email, pass = password) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(pass);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
// Tapping a saved account fills the form after an IPC round trip.
const filledEmail = (page) =>
  page.waitForFunction(
    () => document.querySelector('input[type="email"]')?.value,
  );
async function signOut(page) {
  await page.getByRole("button", { name: /Account menu/ }).click();
  await page.getByRole("menuitem", { name: "Sign out" }).click();
  await page
    .getByRole("dialog")
    .getByRole("button", { name: "Confirm", exact: true })
    .click();
  await page.getByRole("button", { name: "Sign in", exact: true }).waitFor();
}

(async () => {
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  let browser;
  try {
    const page = await app.firstWindow();
    page.setDefaultTimeout(15000);
    // First sign-in: no saved accounts yet; "Remember" is on by default.
    await page.getByRole("button", { name: "Sign in", exact: true }).waitFor();
    assert.equal(
      await page.getByRole("heading", { name: "Saved accounts" }).count(),
      0,
    );
    assert.ok(await page.getByLabel(/Remember this account/).isChecked());
    await signIn(page, "staff@example.test");
    await signOut(page);

    // Saved: password encrypted on disk, shown as a one-tap account.
    const raw = fs.readFileSync(savedFile, "utf8");
    assert.ok(raw.includes("staff@example.test"));
    assert.ok(
      !raw.includes(password),
      "password must not be stored in plain text",
    );
    const account = page.getByRole("button", {
      name: /Use saved account CCIS staff member/i,
    });
    await account.waitFor();
    await page.getByText("Password saved").waitFor();
    await page.screenshot({
      path: path.join(output, "remember-01-saved-account.png"),
    });
    await account.click();
    await filledEmail(page);
    assert.equal(
      await page.getByLabel("Email address", { exact: true }).inputValue(),
      "staff@example.test",
    );
    assert.equal(
      await page.getByLabel("Password", { exact: true }).inputValue(),
      password,
    );
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
    await signOut(page);

    // Manual entry still works alongside the saved list.
    await page.getByRole("button", { name: "Use a different account" }).count();
    await signIn(page, "dco@example.test");
    // An administrator resets the staff password; the saved one goes stale.
    const reset = await page.evaluate(
      ([id, pass]) =>
        window.dms.call("saveUser", {
          id,
          name: "CCIS staff member",
          email: "staff@example.test",
          role: "staff",
          office_id: "CCIS",
          active: true,
          password: pass,
        }),
      [staffId, "Reset-by-admin-2026"],
    );
    assert.ok(reset.ok, reset.error);
    await signOut(page);
    await page
      .getByRole("button", { name: /Use saved account CCIS staff member/i })
      .click();
    await filledEmail(page);
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page
      .getByRole("alert")
      .filter({ hasText: "saved password for this account no longer works" })
      .waitFor();
    assert.equal(
      await page.getByLabel("Password", { exact: true }).inputValue(),
      "",
    );
    await page.screenshot({
      path: path.join(output, "remember-02-stale-password.png"),
    });
    await page
      .getByLabel("Password", { exact: true })
      .fill("Reset-by-admin-2026");
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
    await signOut(page);
    await page
      .getByRole("listitem")
      .filter({ hasText: "staff@example.test" })
      .getByText("Password saved")
      .waitFor();

    // Unticking "Remember" forgets the account after sign-in.
    await page
      .getByRole("button", { name: /Use saved account CCIS staff member/i })
      .click();
    await filledEmail(page);
    await page.getByLabel(/Remember this account/).uncheck();
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
    await signOut(page);
    assert.equal(
      await page
        .getByRole("button", { name: /Use saved account CCIS staff member/i })
        .count(),
      0,
    );
    // The remove (x) button forgets an account without signing in.
    await page
      .getByRole("button", {
        name: "Remove dco@example.test from saved accounts",
      })
      .click();
    await page
      .getByRole("heading", { name: "Saved accounts" })
      .waitFor({ state: "detached" });
    console.log(
      "desktop: save, tap-to-fill, stale password, untick and remove ok",
    );

    // Office portal in a browser (phone size): only name and email kept.
    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await page.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const phone = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
    });
    phone.setDefaultTimeout(15000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(phone, "staff@example.test", "Reset-by-admin-2026");
    await signOut(phone);
    const stored = await phone.evaluate(() =>
      localStorage.getItem("bisu-dms-saved-accounts"),
    );
    assert.ok(stored.includes("staff@example.test"));
    assert.ok(
      !stored.includes("Reset-by-admin-2026"),
      "portal must not store passwords",
    );
    await phone
      .getByRole("button", { name: /Use saved account CCIS staff member/i })
      .click();
    await filledEmail(phone);
    assert.equal(
      await phone.getByLabel("Email address", { exact: true }).inputValue(),
      "staff@example.test",
    );
    assert.equal(
      await phone.getByLabel("Password", { exact: true }).inputValue(),
      "",
    );
    await phone.screenshot({
      path: path.join(output, "remember-03-portal-phone.png"),
    });
    console.log(
      "PASS: saved sign-ins work on the desktop (encrypted) and in the portal (email only).",
    );
  } finally {
    await browser?.close();
    await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
