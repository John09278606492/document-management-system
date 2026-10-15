// Blank form import through the real UI. On the desktop, the DCO imports a
// folder of blank forms: the plan is reviewed (new BISU forms and newer
// revisions update the official list), then imported, and the templates
// preview. In a browser, the DCO uploads more forms; office staff see the
// imported forms and preview them. Disposable workspace.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const { main: makeFixtures } = require("../tests/fixtures/make-form-fixtures.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-import-"));
const profile = path.join(root, "profile");
const forms = path.join(root, "Blank forms");
const later = path.join(root, "More forms");
const password = "Import-check-2026";
const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.saveUser({ name: "CCIS staff", email: "staff@example.test", password, role: "staff", office_id: "CCIS" });
// A template from before blank forms were required (no file attached).
const cash = store.saveTemplate(
  { name: "Daily cash count", office_id: "FIN", form_code: "F-ADF-FIN-004", retention_years: 5 },
  path.join(appPath, "tests/fixtures/preview.docx"),
);
store.run("UPDATE templates SET file_id=NULL WHERE id=?", cash);
store.close();
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
const shot = (page, name) => page.screenshot({ path: path.join(output, `import-${name}.png`) });

async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
const nav = (page, name) => page.getByRole("navigation").getByRole("button", { name }).click();

(async () => {
  await makeFixtures(forms);
  fs.mkdirSync(later);
  // Uploaded later from a browser: an outdated revision (not selected).
  fs.renameSync(path.join(forms, "Submission log.docx"), path.join(later, "Submission log.docx"));
  fs.copyFileSync(path.join(forms, "Plain letter.docx"), path.join(forms, "F-SAS-REG-021 Clients Request Slip.docx"));
  const app = await electron.launch({ args: [appPath], env, executablePath: process.env.DMS_ELECTRON_PATH || undefined });
  let browser;
  try {
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(30000);
    await signIn(desktop, "dco@example.test");
    await nav(desktop, "Form templates");
    await desktop.locator(".template-table tbody tr").filter({ hasText: "Daily cash count" }).getByText("No blank form attached").waitFor();
    await desktop.getByText("1 template has no blank form.", { exact: false }).waitFor();
    await app.evaluate(({ dialog: d }, folder) => {
      d.showOpenDialog = async () => ({ canceled: false, filePaths: [folder] });
    }, forms);
    await desktop.getByRole("button", { name: "Import blank forms" }).first().click();
    const dialog = desktop.getByRole("dialog");
    await dialog.getByText("Nothing changes until you review").waitFor();
    await dialog.getByRole("button", { name: "Choose folder" }).click();
    await dialog.getByRole("button", { name: /^Import \d+ forms?$/ }).waitFor({ timeout: 90000 });
    // 11 files: 8 importable; skipped: an older duplicate, a plain letter
    // without a code, and a photo (not a blank form document).
    assert.equal(await dialog.getByRole("button", { name: /^Import 8 forms$/ }).count(), 1);
    await dialog.getByText("7 new templates").waitFor();
    await dialog.getByText("1 attached").waitFor();
    const row = (name) => dialog.locator("tr").filter({ hasText: name });
    await row("Request slip scan.pdf").getByText("read from a scan").waitFor();
    await row("Clients Request Slip").getByText("code from the file name").waitFor();
    await row("Clearance request.docx").getByText("New BISU form").first().waitFor();
    await row("Clearance request.docx").getByText("Student Clearance Request").waitFor();
    await row("Faculty Reports Log.docx").getByText(/the list will be updated to Rev\. 3/).waitFor();
    await row("Clearance request.docx").scrollIntoViewIfNeeded();
    // Any listed file can be previewed before importing.
    await row("Clearance request.docx").getByRole("button", { name: "Preview Clearance request.docx" }).click();
    const pending = desktop.getByRole("dialog").filter({ hasText: "Preview before saving" });
    await pending.frameLocator('iframe[title="Word document preview"]').getByText("STUDENT CLEARANCE REQUEST").waitFor();
    await pending.getByRole("button", { name: "Close preview" }).click();
    await pending.waitFor({ state: "hidden" });
    await shot(desktop, "01-review");
    await dialog.getByRole("button", { name: /^Skipped/ }).click();
    await row("Faculty Load old.docx").getByText(/same code/).waitFor();
    await row("Plain letter.docx").getByText(/No BISU form code/).waitFor();
    await row("Request slip photo.jpg").getByText(/Not a blank form/).waitFor();
    await dialog.getByRole("button", { name: /^Can be imported/ }).click();
    // Leave the HTE form out to show per-file choice.
    await dialog.getByRole("checkbox", { name: "Import HTE Feedback.docx" }).uncheck();
    await dialog.getByRole("button", { name: "Import 7 forms" }).click();
    await dialog.getByRole("heading", { name: "Import finished" }).waitFor();
    await dialog.getByText("6 new templates · 1 blank form attached · 0 replaced").waitFor();
    await shot(desktop, "02-done");
    await dialog.getByRole("button", { name: "View form library" }).click();
    await dialog.waitFor({ state: "hidden" });
    assert.equal(await desktop.getByText("No blank form attached").count(), 0);
    // Filter the library by who can use a form.
    const scope = desktop.getByRole("combobox", { name: "Available to" });
    await scope.click();
    await scope.fill("FIN");
    await desktop.getByRole("option", { name: /FIN/ }).click();
    assert.deepEqual(await desktop.locator(".template-table .template-name").allInnerTexts(), ["Daily Cash Count"]);
    await scope.click();
    await scope.fill("campus");
    await desktop.getByRole("option", { name: /All offices \(campus-wide\)/ }).click();
    assert.equal(await desktop.locator(".template-table .template-name").count(), 6);
    await shot(desktop, "02b-library");
    await scope.click();
    await desktop.getByRole("option", { name: /Available to: everyone/ }).click();

    const card = desktop.locator(".template-table tbody tr").filter({ hasText: "Faculty Load" });
    await card.getByText("All offices", { exact: true }).waitFor();
    await card.getByRole("button", { name: /^Preview / }).click();
    await desktop
      .getByRole("dialog")
      .frameLocator('iframe[title="Word document preview"]')
      .getByText("First Semester, A.Y. 2026 - 2027")
      .waitFor();
    await shot(desktop, "03-preview");
    await desktop.getByRole("button", { name: "Close", exact: true }).click();
    // The official list now has the new form and the newer revision.
    await desktop.getByRole("button", { name: "Official BISU forms" }).click();
    await desktop.getByLabel("Search official forms").fill("F-AQA-QAS-123");
    const added = desktop.locator(".official-table tbody tr").filter({ hasText: "F-AQA-QAS-123" });
    await added.getByText("Added from upload").waitFor();
    await added.getByText("Student Clearance Request").waitFor();
    await added.getByRole("button", { name: "File this form" }).waitFor();
    await desktop.getByLabel("Search official forms").fill("F-AQA-INS-038");
    const updated = desktop.locator(".official-table tbody tr").filter({ hasText: "F-AQA-INS-038" });
    await updated.getByText("Revision updated").waitFor();
    await updated.getByText(/Rev\. 3/).waitFor();
    await shot(desktop, "04-official-list");
    console.log("desktop: folder read, plan reviewed, 7 forms imported, list updated, previews");

    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });

    // The DCO in a browser uploads more forms.
    const dcoPage = await browser.newPage({ viewport: { width: 1280, height: 860 } });
    dcoPage.setDefaultTimeout(60000);
    await dcoPage.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(dcoPage, "dco@example.test");
    await nav(dcoPage, "Form templates");
    await dcoPage.getByRole("button", { name: "Import blank forms" }).first().click();
    const upload = dcoPage.getByRole("dialog");
    assert.equal(await upload.getByRole("button", { name: "Choose folder" }).count(), 0, "browsers upload files");
    const chooser = dcoPage.waitForEvent("filechooser");
    await upload.getByRole("button", { name: "Choose files" }).click();
    await (await chooser).setFiles([path.join(later, "Submission log.docx")]);
    await upload.getByRole("button", { name: "Import 0 forms" }).waitFor();
    // Uploaded from a browser, previewed before importing.
    await upload.getByRole("button", { name: "Preview Submission log.docx" }).click();
    const browserPreview = dcoPage.getByRole("dialog").filter({ hasText: "Preview before saving" });
    await browserPreview.frameLocator('iframe[title="Word document preview"]').getByText("FACULTY SUBMISSION MONITORING LOG").waitFor();
    await browserPreview.getByRole("button", { name: "Close preview" }).click();
    await upload.locator("tr").filter({ hasText: "Submission log.docx" }).getByText(/Outdated revision/).waitFor();
    await upload.getByRole("checkbox", { name: "Import Submission log.docx" }).check();
    await upload.getByRole("button", { name: "Import 1 form" }).click();
    await upload.getByText("1 new template · 0 blank forms attached · 0 replaced").waitFor();
    await upload.getByRole("button", { name: "Close", exact: true }).click();
    console.log("browser: DCO uploaded and imported a form");

    // Office staff see and preview imported forms; no import button.
    const office = await browser.newPage({ viewport: { width: 1280, height: 860 } });
    office.setDefaultTimeout(30000);
    await office.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(office, "staff@example.test");
    await nav(office, "Form templates");
    assert.equal(await office.getByRole("button", { name: "Import blank forms" }).count(), 0);
    const officeCard = office
      .locator(".template-table tbody tr")
      .filter({ has: office.locator(".template-name", { hasText: /^Request Slip$/ }) });
    await officeCard.getByRole("button", { name: /^Preview / }).click();
    await office.getByRole("dialog").locator("canvas, img").first().waitFor();
    await shot(office, "05-office-preview");
    console.log("office browser: imported scan previews; no import button");
  } finally {
    await browser?.close();
    await app.close();
  }
  const check = new Store(path.join(profile, "workspace"));
  try {
    const rows = check.all("SELECT t.form_code, f.original_name FROM templates t JOIN files f ON f.id=t.file_id ORDER BY t.form_code");
    assert.deepEqual(
      rows.map((r) => `${r.form_code} ${r.original_name}`),
      [
        "F-ADF-ADM-003 Travel Order.pdf",
        "F-ADF-FIN-004 Daily Cash Count.xlsx",
        "F-AQA-INS-006 Faculty Load.docx",
        "F-AQA-INS-007 Submission log.docx",
        "F-AQA-INS-038 Faculty Reports Log.docx",
        "F-AQA-QAS-022 Request slip scan.pdf",
        "F-AQA-QAS-123 Clearance request.docx",
        "F-SAS-REG-021 F-SAS-REG-021 Clients Request Slip.docx",
      ],
    );
    assert.equal(check.one("SELECT COUNT(*) n FROM official_forms").n, 2);
  } finally {
    check.close();
  }
  console.log("PASS: blank forms imported (desktop folder and browser upload), official list updated from the files, previewable everywhere.");
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
