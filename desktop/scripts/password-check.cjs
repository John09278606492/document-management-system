// Every password field has a working show/hide toggle; confirmation fields
// report whether the passwords match. Disposable workspace; screenshots in
// output/playwright/password-*.png.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-password-"));
const env = {
  ...process.env,
  DMS_DATA_DIR: path.join(root, "profile"),
  DMS_PORTAL_PORT: "0",
};
delete env.ELECTRON_RUN_AS_NODE;
const password = "Password-check-2026";

// Each visible password field must sit next to a toggle that reveals it.
async function everyFieldToggles(scope, label) {
  const fields = scope.locator(".password-input");
  const count = await fields.count();
  assert.ok(count > 0, `${label}: no password fields found`);
  assert.equal(
    await scope
      .locator('input[type="password"]:not(.password-input input)')
      .count(),
    0,
    `${label}: a password field has no show/hide button`,
  );
  for (let i = 0; i < count; i++) {
    const field = fields.nth(i);
    const input = field.locator("input");
    await input.fill(`Typed-${i}-secret`);
    assert.equal(await input.getAttribute("type"), "password");
    await field.getByRole("button", { name: "Show password" }).click();
    assert.equal(
      await input.getAttribute("type"),
      "text",
      `${label}: field ${i} not revealed`,
    );
    assert.equal(await input.inputValue(), `Typed-${i}-secret`);
    await field.getByRole("button", { name: "Hide password" }).click();
    assert.equal(
      await input.getAttribute("type"),
      "password",
      `${label}: field ${i} not hidden again`,
    );
  }
  return count;
}
async function matchCheck(scope, first, confirm) {
  await scope.getByLabel(first, { exact: true }).fill(password);
  await scope.getByLabel(confirm, { exact: true }).fill(password + "x");
  await scope.getByText("Passwords don't match yet").waitFor();
  await scope.getByLabel(confirm, { exact: true }).fill(password);
  await scope.getByText("Passwords match", { exact: true }).waitFor();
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
    // First-run setup: password + confirm.
    await page.getByRole("button", { name: "Create workspace" }).waitFor();
    assert.equal(await everyFieldToggles(page, "setup"), 2);
    await page.getByLabel("Full name", { exact: true }).fill("Records Officer");
    await page
      .getByLabel("Email address", { exact: true })
      .fill("dco@example.test");
    await matchCheck(page, "Password", "Confirm password");
    await page.getByLabel("Password", { exact: true }).press("Enter");
    await page
      .getByRole("button", { name: "Show password" })
      .first()
      .click()
      .catch(() => {});
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();

    // Change password dialog: current, new, confirm.
    await page.getByRole("button", { name: /Account menu/ }).click();
    await page.getByRole("menuitem", { name: "Account settings" }).click();
    await page
      .getByRole("button", { name: "Change password", exact: true })
      .click();
    const change = page.getByRole("dialog");
    assert.equal(await everyFieldToggles(change, "change password"), 3);
    await matchCheck(change, "New password", "Confirm new password");
    await change.getByRole("button", { name: "Show password" }).nth(1).click();
    await page.screenshot({
      path: path.join(output, "password-01-change-dialog.png"),
    });
    await change.getByRole("button", { name: "Cancel", exact: true }).click();

    // Add member dialog: initial password.
    await page
      .getByRole("navigation")
      .getByRole("button", { name: "User management" })
      .click();
    await page.getByRole("button", { name: "Add user", exact: true }).click();
    assert.equal(
      await everyFieldToggles(page.getByRole("dialog"), "add member"),
      1,
    );
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "Cancel", exact: true })
      .click();

    // Sign-in screen.
    await page.getByRole("button", { name: /Account menu/ }).click();
    await page.getByRole("menuitem", { name: "Sign out" }).click();
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "Confirm", exact: true })
      .click();
    await page.getByRole("button", { name: "Sign in", exact: true }).waitFor();
    assert.equal(await everyFieldToggles(page, "sign in"), 1);
    await page.getByLabel("Password", { exact: true }).fill(password);
    await page.getByRole("button", { name: "Show password" }).click();
    await page.screenshot({
      path: path.join(output, "password-02-sign-in-shown.png"),
    });
    console.log(
      "desktop: setup, sign-in, change password and add member fields toggle",
    );

    // Portal on a phone: registration form.
    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await page.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const phone = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    });
    phone.setDefaultTimeout(15000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await phone.getByRole("button", { name: "Sign in", exact: true }).waitFor();
    assert.equal(await everyFieldToggles(phone, "portal sign in"), 1);
    await phone
      .getByRole("button", { name: "Create an office account" })
      .click();
    const registration = phone.getByRole("dialog");
    assert.equal(await everyFieldToggles(registration, "registration"), 2);
    await matchCheck(registration, "Password", "Confirm password");
    await phone.screenshot({
      path: path.join(output, "password-03-portal-registration.png"),
    });
    console.log(
      "PASS: every password field can be shown and hidden; confirmations report matches.",
    );
  } finally {
    await browser?.close();
    await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
