// Campus-wide templates through the UI: the DCO creates one on the
// desktop; a CCIS staff member on a phone sees, previews and submits it,
// and the completed form is filed under CCIS. Disposable workspace.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-campus-"));
const profile = path.join(root, "profile");
const password = "Campus-check-2026";
const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.saveUser({
  name: "CCIS staff",
  email: "staff@example.test",
  password,
  role: "staff",
  office_id: "CCIS",
});
store.saveTemplate(
  {
    name: "HR payroll sheet",
    office_id: "HRM",
    form_code: "F-ADF-HRM-020",
    retention_years: 5,
  },
  path.join(__dirname, "../tests/fixtures/preview.docx"),
);
store.close();
// Word forms with the official code in the footer, like real BISU forms
// (F-ADF-HRM-115 is not in the official list: it is added from the form).
const { docx } = require("../tests/fixtures/make-form-fixtures.cjs");
const blank = path.join(root, "Leave application form.docx");
const completed = path.join(root, "My leave application.docx");
const HEADER = ["Republic of the Philippines", "BOHOL ISLAND STATE UNIVERSITY"];
const footer = "F-ADF-HRM-115  |  Rev. 0  |  07/01/24  |  Page 1 of 1";
const makeForms = () =>
  Promise.all([
    docx(blank, { header: HEADER, body: ["LEAVE APPLICATION", "Name: ________", "Dates: ________", "Reason: ________"], footer }),
    docx(completed, { header: HEADER, body: ["LEAVE APPLICATION", "Name: CCIS staff", "Dates: Oct 20-22", "Reason: Family"], footer }),
  ]);
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;

async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}

(async () => {
  await makeForms();
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  let browser;
  try {
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(20000);
    await signIn(desktop, "dco@example.test");
    await desktop
      .getByRole("navigation")
      .getByRole("button", { name: "Form templates" })
      .click();
    await desktop
      .getByRole("button", { name: "Add template", exact: true })
      .click();
    const dialog = desktop.getByRole("dialog");
    // A template starts from its blank form: the details are read from it.
    await dialog
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await dialog.getByText("Choose the blank form file").first().waitFor();
    await app.evaluate(({ dialog: d }, file) => {
      d.showOpenDialog = async () => ({ canceled: false, filePaths: [file] });
    }, blank);
    await dialog
      .getByRole("button", { name: "Choose the blank form file" })
      .click();
    await dialog.getByText("Leave application form.docx").waitFor();
    await dialog.getByText("New BISU form").waitFor();
    await dialog.getByText(/Filled in the name, form code, keywords and availability/).waitFor();
    assert.equal(
      await dialog.getByLabel("Template name", { exact: true }).inputValue(),
      "Leave Application",
    );
    assert.equal(
      await dialog.getByLabel("Registered form code").inputValue(),
      "F-ADF-HRM-115",
    );
    assert.equal(
      await dialog.getByRole("combobox", { name: "Available to", exact: true }).inputValue(),
      "All offices (campus-wide)",
    );
    await dialog
      .getByLabel("Template name", { exact: true })
      .fill("Leave application");
    await dialog
      .getByLabel("Matching keywords (comma separated)")
      .fill("leave, vacation");
    await dialog.getByLabel("Retention (years)", { exact: true }).fill("7");
    await desktop.screenshot({
      path: path.join(output, "campus-01-dco-dialog.png"),
    });
    await dialog
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await dialog.waitFor({ state: "hidden" });
    await desktop.getByText("All offices", { exact: true }).first().waitFor();
    console.log("desktop: DCO created a campus-wide template");

    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const phone = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    });
    phone.setDefaultTimeout(20000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(phone, "staff@example.test");
    await phone
      .getByRole("navigation")
      .getByRole("button", { name: "Form templates" })
      .click();
    const card = phone
      .locator(".template-table tbody tr")
      .filter({ hasText: "Leave application" });
    await card.getByText("All offices", { exact: true }).waitFor();
    assert.equal(
      await phone.getByText("HR payroll sheet").count(),
      0,
      "HRM-only template must stay private",
    );
    await phone.screenshot({
      path: path.join(output, "campus-02-staff-templates.png"),
    });
    await card.getByRole("button", { name: /^Preview / }).click();
    await phone
      .getByRole("dialog")
      .frameLocator('iframe[title="Word document preview"]')
      .getByText("LEAVE APPLICATION")
      .waitFor();
    await phone.getByRole("button", { name: "Close", exact: true }).click();

    await card.getByRole("button", { name: "Use template" }).click();
    const form = phone.getByRole("dialog");
    assert.match(
      await form.getByLabel("Filing office", { exact: true }).inputValue(),
      /^CCIS/,
    );
    assert.equal(
      await form
        .getByRole("combobox", { name: "Form template (optional)" })
        .inputValue(),
      "Leave Application",
    );
    const chooser = phone.waitForEvent("filechooser");
    await form.getByRole("button", { name: /^(Choose a document file|Upload the filled-in file)/ }).click();
    await (await chooser).setFiles(completed);
    await form.getByText("My leave application.docx").waitFor();
    await form
      .getByLabel("Document title", { exact: true })
      .fill("Leave application - CCIS staff");
    await form
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await form.waitFor({ state: "hidden" });
    console.log(
      "phone: CCIS staff saw, previewed and submitted the campus-wide form",
    );
  } finally {
    await browser?.close();
    await app.close();
  }
  const check = new Store(path.join(profile, "workspace"));
  try {
    const doc = check.one(
      "SELECT d.office_id, t.name template FROM documents d JOIN templates t ON t.id=d.template_id WHERE d.title=?",
      "Leave application - CCIS staff",
    );
    assert.equal(doc.office_id, "CCIS");
    assert.equal(doc.template, "Leave Application");
  } finally {
    check.close();
  }
  console.log(
    "PASS: campus-wide template created by the DCO, used by another office, filed under that office.",
  );
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
