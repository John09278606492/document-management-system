// Visual check of the searchable dropdowns inside dialogs, in a
// disposable workspace. Screenshots go to output/playwright/.
const { _electron: electron } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-dropdowns-"));
const profile = path.join(root, "profile");
const password = "Dropdown-check-2026";
const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.close();
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
(async () => {
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  try {
    const page = await app.firstWindow();
    page.setDefaultTimeout(15000);
    await page
      .getByLabel("Email address", { exact: true })
      .fill("dco@example.test");
    await page.getByLabel("Password", { exact: true }).fill(password);
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();

    await page
      .getByRole("button", { name: "File document", exact: true })
      .first()
      .click();
    const office = page.getByRole("combobox", {
      name: "Filing office",
      exact: true,
    });
    await office.click();
    await office.fill("coll");
    await page.getByRole("listbox").waitFor();
    assert.ok((await page.getByRole("option").count()) > 1);
    await page.screenshot({
      path: path.join(output, "30-dropdown-office.png"),
    });
    // Escape closes only the dropdown, not the dialog.
    await page.keyboard.press("Escape");
    assert.equal(await page.getByRole("listbox").count(), 0);
    assert.equal(await page.getByRole("dialog").count(), 1);
    await page.keyboard.press("Escape");
    await page.getByRole("dialog").waitFor({ state: "hidden" });

    await page
      .getByRole("navigation")
      .getByRole("button", { name: "User management" })
      .click();
    await page.getByRole("button", { name: "Add user", exact: true }).click();
    await page
      .getByRole("combobox", { name: "Access role", exact: true })
      .click();
    await page.getByRole("listbox").waitFor();
    await page.screenshot({ path: path.join(output, "31-dropdown-role.png") });
    console.log(
      "PASS: searchable dropdowns open, filter, and close independently of dialogs.",
    );
  } finally {
    await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
