// Consistent formatting through the real UI: names, titles, codes and emails
// are tidied when the field is left (the server formats them too).
const { _electron: electron } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-format-ui-"));
const profile = path.join(root, "profile");
const password = "Format-check-2026";
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;

(async () => {
  const app = await electron.launch({ args: [appPath], env, executablePath: process.env.DMS_ELECTRON_PATH || undefined });
  try {
    const page = await app.firstWindow();
    page.setDefaultTimeout(20000);
    // First-run setup: the name and email are tidied on leaving the field.
    const name = page.getByLabel("Full name", { exact: true });
    await name.fill("  ana   REYES ");
    await page.getByLabel("Email address", { exact: true }).click();
    assert.equal(await name.inputValue(), "Ana Reyes");
    const email = page.getByLabel("Email address", { exact: true });
    await email.fill(" Ana.Reyes@BISU.edu.ph");
    await page.getByLabel("Password", { exact: true }).click();
    assert.equal(await email.inputValue(), "ana.reyes@bisu.edu.ph");
    await page.getByLabel("Password", { exact: true }).fill(password);
    await page.getByLabel("Confirm password", { exact: true }).fill(password);
    await page.getByRole("button", { name: "Create workspace", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();

    // A workspace member.
    await page.getByRole("navigation").getByRole("button", { name: "User management" }).click();
    await page.getByRole("button", { name: "Add user", exact: true }).click();
    const dialog = page.getByRole("dialog");
    await dialog.getByLabel("Full name", { exact: true }).fill("juan dela cruz jr");
    await dialog.getByLabel("Email address", { exact: true }).click();
    assert.equal(await dialog.getByLabel("Full name", { exact: true }).inputValue(), "Juan Dela Cruz Jr.");
    await dialog.getByLabel("Email address", { exact: true }).fill("JUAN@BISU.EDU.PH");
    await dialog.getByLabel("Full name", { exact: true }).click();
    assert.equal(await dialog.getByLabel("Email address", { exact: true }).inputValue(), "juan@bisu.edu.ph");
    await page.screenshot({ path: path.join(output, "format-01-member.png") });
    await dialog.getByRole("button", { name: "Cancel" }).click();

    // An office: title-cased name, capitalized code.
    await page.getByRole("navigation").getByRole("button", { name: "Offices" }).click();
    await page.getByRole("button", { name: "Add office", exact: true }).click();
    await dialog.getByLabel("Office code", { exact: true }).fill("gso");
    await dialog.getByLabel("Office name", { exact: true }).click();
    assert.equal(await dialog.getByLabel("Office code", { exact: true }).inputValue(), "GSO");
    await dialog.getByLabel("Office name", { exact: true }).fill("GENERAL SERVICES OFFICE");
    await dialog.getByLabel("Office code", { exact: true }).click();
    assert.equal(await dialog.getByLabel("Office name", { exact: true }).inputValue(), "General Services Office");
    await dialog.getByRole("button", { name: "Cancel" }).click();
    console.log("UI: names, emails, office names and codes are tidied on leaving the field");
  } finally {
    await app.close();
  }
  const check = new Store(path.join(profile, "workspace"));
  try {
    assert.equal(check.one("SELECT name FROM users").name, "Ana Reyes");
  } finally {
    check.close();
  }
  console.log("PASS: consistent formatting of names, titles, codes and emails.");
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
