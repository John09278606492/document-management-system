// Reading filed documents through the real UI. The DCO files a Word form on
// the desktop: the footer code, revision, office and title fill in, and the
// form is registered as a template in one click. An outdated revision is
// flagged. Then: search inside documents, the official forms list, and the
// index status. A Registrar staff member scans a paper form with a phone; the
// photo is OCR'd on the server and recognized. Disposable workspace.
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
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-footer-"));
const profile = path.join(root, "profile");
const forms = path.join(root, "forms");
const password = "Footer-check-2026";
const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.saveUser({
  name: "Registrar staff",
  email: "reg@example.test",
  password,
  role: "staff",
  office_id: "REG",
});
store.close();
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
const shot = (page, name) => page.screenshot({ path: path.join(output, `footer-${name}.png`) });

async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
const nav = (page, name) => page.getByRole("navigation").getByRole("button", { name }).click();

(async () => {
  await makeFixtures(forms);
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  let browser;
  try {
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(30000);
    await signIn(desktop, "dco@example.test");
    const pick = (file) =>
      app.evaluate(({ dialog: d }, f) => {
        d.showOpenDialog = async () => ({ canceled: false, filePaths: [f] });
      }, file);

    // 1. The DCO adds Faculty Load from the official list, with its blank form.
    await nav(desktop, "Form templates");
    await desktop.getByRole("button", { name: "Official BISU forms" }).click();
    await desktop.getByLabel("Search official forms").fill("faculty load");
    await pick(path.join(forms, "Faculty Load.docx"));
    await desktop
      .locator(".official-table tbody tr")
      .filter({ hasText: "F-AQA-INS-006" })
      .getByRole("button", { name: "Add as template" })
      .click();
    // The template form opens filled in from the list; the blank form is
    // chosen, previewed, then saved.
    const tdialog = desktop.getByRole("dialog");
    assert.equal(await tdialog.getByLabel("Template name", { exact: true }).inputValue(), "Faculty Load");
    assert.equal(await tdialog.getByLabel("Registered form code").inputValue(), "F-AQA-INS-006");
    await tdialog.getByRole("button", { name: "Choose the blank form file" }).click();
    await tdialog.getByText("In the official list").waitFor();
    await tdialog.getByRole("button", { name: "Preview file before saving" }).click();
    const pending = desktop.getByRole("dialog").filter({ hasText: "Preview before saving" });
    await pending.frameLocator('iframe[title="Word document preview"]').getByText("First Semester, A.Y. 2026 - 2027").waitFor();
    await shot(desktop, "00-template-preview-before-saving");
    await pending.getByRole("button", { name: "Close preview" }).click();
    await pending.waitFor({ state: "hidden" });
    await tdialog.getByRole("button", { name: "Save changes", exact: true }).click();
    await tdialog.waitFor({ state: "hidden" });
    await desktop
      .locator(".official-table tbody tr")
      .filter({ hasText: "F-AQA-INS-006" })
      .getByRole("button", { name: "File this form" })
      .waitFor();

    // 2. Filing a copy: code, revision, office, title and template fill in.
    await nav(desktop, "All documents");
    await desktop.getByRole("button", { name: "File document", exact: true }).first().click();
    let dialog = desktop.getByRole("dialog");
    await dialog.getByRole("button", { name: "Choose a document file" }).click();
    const panel = dialog.locator(".doc-reading").first();
    await panel.getByText("F-AQA-INS-006", { exact: true }).waitFor();
    await panel.getByText("Current revision").waitFor();
    await panel.getByText("Rev. 2 · effective").waitFor();
    await panel.getByText(/Filled in the filing office and form template/).waitFor();
    assert.match(await dialog.getByRole("combobox", { name: "Filing office" }).inputValue(), /^CCIS/);
    assert.equal(await dialog.getByLabel("Document title", { exact: true }).inputValue(), "Faculty Load");
    assert.equal(await dialog.getByRole("combobox", { name: "Form template (optional)" }).inputValue(), "Faculty Load");
    await dialog.locator(".code-check.ok").waitFor();
    await shot(desktop, "01-word-form-read");
    await dialog.getByRole("button", { name: "File document", exact: true }).click();
    await dialog.waitFor({ state: "hidden" });
    console.log("desktop: template added with its blank form; copy read, fields and template filled");

    // 3. Undo restores what was there before the reading.
    await desktop.getByRole("button", { name: "File document", exact: true }).first().click();
    dialog = desktop.getByRole("dialog");
    await pick(path.join(forms, "Faculty Load old.docx"));
    await dialog.getByRole("button", { name: "Choose a document file" }).click();
    await panel.getByText("Outdated revision").waitFor();
    await panel.getByText(/official list has Rev\. 2/).waitFor();
    await panel.getByRole("button", { name: "Undo" }).click();
    assert.equal(await dialog.getByLabel("Document title", { exact: true }).inputValue(), "Faculty Load old");
    await dialog.getByLabel("Document title", { exact: true }).fill("Faculty load — old form");
    await dialog.getByRole("combobox", { name: "Filing office" }).click();
    await dialog.getByRole("combobox", { name: "Filing office" }).fill("CCIS");
    await desktop.getByRole("option", { name: /CCIS/ }).first().click();
    await shot(desktop, "02-outdated-revision");
    await dialog.getByRole("button", { name: "File document", exact: true }).click();
    await dialog.waitFor({ state: "hidden" });
    console.log("desktop: outdated revision flagged; undo works");

    // 4. Text index → outdated-forms tab and search inside documents.
    await desktop.getByRole("button", { name: /Outdated forms/ }).waitFor({ timeout: 30000 });
    await desktop.getByRole("button", { name: /Outdated forms/ }).click();
    await desktop.locator("tbody tr").filter({ hasText: "old form" }).waitFor();
    assert.equal(await desktop.locator("tbody tr").count(), 1);
    await desktop.getByRole("button", { name: "All records", exact: true }).click();
    await desktop.getByLabel("Filter documents").fill("technology department");
    await desktop.locator(".content-snippet mark").first().waitFor();
    await desktop.getByText(/contains these words in its text|contain these words in their text/).waitFor();
    await shot(desktop, "03-search-inside");
    await desktop.getByLabel("Filter documents").fill("");
    console.log("desktop: outdated-form tab and content search work");

    // 5. Official forms list and index status.
    await nav(desktop, "Form templates");
    await desktop.getByRole("button", { name: "Official BISU forms" }).click();
    await desktop.getByLabel("Search official forms").fill("faculty load");
    const row = desktop.locator(".official-table tbody tr").filter({ hasText: "F-AQA-INS-006" });
    await row.getByRole("button", { name: "File this form" }).waitFor();
    await desktop.getByLabel("Search official forms").fill("request slip");
    await desktop.locator(".official-table tbody tr").filter({ hasText: "F-AQA-QAS-022" })
      .getByRole("button", { name: "Add as template" }).waitFor();
    await shot(desktop, "04-official-forms");
    await nav(desktop, "Settings");
    await desktop.getByRole("heading", { name: "Search inside documents" }).waitFor();
    await desktop.getByText(/All 2 file versions read/).waitFor({ timeout: 30000 });
    console.log("desktop: official forms list and index status shown");

    // 6. Phone: Registrar staff scans the paper form; OCR recognizes it.
    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const phone = await browser.newPage({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    phone.setDefaultTimeout(45000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(phone, "reg@example.test");
    await nav(phone, "All documents").catch(() => {});
    await phone.getByRole("button", { name: "File document", exact: true }).first().click();
    await phone.getByRole("button", { name: "Scan pages with phone" }).click();
    await phone.getByLabel("Choose document photos").setInputFiles(path.join(forms, "Request slip photo.jpg"));
    await phone.getByLabel("PDF file name").fill("IMG 20241105");
    await phone.getByRole("button", { name: "Use this PDF", exact: true }).click();
    const phonePanel = phone.getByRole("dialog").locator(".doc-reading");
    await phonePanel.getByText("F-AQA-QAS-022", { exact: true }).waitFor();
    await phonePanel.getByText("Scanned image · text recognition").waitFor();
    assert.equal(await phone.getByLabel("Document title", { exact: true }).inputValue(), "Request Slip");
    await phonePanel.scrollIntoViewIfNeeded();
    await shot(phone, "05-phone-scan-read");
    await phone.getByRole("dialog").getByRole("button", { name: "File document", exact: true }).click();
    await phone.getByRole("dialog").waitFor({ state: "hidden" });
    console.log("phone: scanned paper form recognized by OCR and filed");
  } finally {
    await browser?.close();
    await app.close();
  }
  const check = new Store(path.join(profile, "workspace"));
  try {
    const rows = check.all("SELECT title, office_id, detected_code, detected_status FROM documents ORDER BY created_at");
    assert.equal(rows.length, 3);
    assert.deepEqual(rows.map((r) => r.office_id), ["CCIS", "CCIS", "REG"]);
    assert.equal(rows[0].detected_status, "current");
    assert.equal(rows[1].detected_status, "obsolete");
    assert.equal(check.one("SELECT COUNT(*) n FROM templates WHERE form_code='F-AQA-INS-006' AND campus_wide=1").n, 1);
  } finally {
    check.close();
  }
  console.log("PASS: footer codes read, fields filled, outdated forms flagged, contents searchable, phone scans recognized.");
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
