// Using a template on a phone, through the real UI: Registrar staff open the
// Request Slip template, scan the filled-in paper copy, review the values read
// from it, and file it; the scan and the filled-in form are both kept. A copy
// of a different form is blocked; the DCO can override on the desktop.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const fixture = (n) => path.join(appPath, "tests/fixtures", n);
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-tfill-"));
const profile = path.join(root, "profile");
const password = "Template-fill-2026";
const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.saveUser({ name: "Registrar staff", email: "reg@example.test", password, role: "staff", office_id: "REG" });
store.saveTemplate(
  { name: "Request Slip", campus_wide: true, form_code: "F-AQA-QAS-022", keywords: "request, slip", retention_years: 5 },
  fixture("request-slip-blank.docx"),
  "Request slip.docx",
);
store.close();
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
const shot = (page, name) => page.screenshot({ path: path.join(output, `tfill-${name}.png`), fullPage: false });

async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
const nav = (page, name) => page.getByRole("navigation").getByRole("button", { name }).click();
async function scanInto(page, photo, name) {
  await page.getByRole("button", { name: /^(Scan the paper copy|Scan pages with phone)/ }).click();
  await page.getByLabel("Choose document photos").setInputFiles(photo);
  await page.getByLabel("PDF file name").fill(name);
  await page.getByRole("button", { name: "Use this PDF", exact: true }).click();
}

(async () => {
  const app = await electron.launch({ args: [appPath], env, executablePath: process.env.DMS_ELECTRON_PATH || undefined });
  let browser;
  try {
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(45000);
    await signIn(desktop, "dco@example.test");
    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const phone = await browser.newPage({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    phone.setDefaultTimeout(60000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(phone, "reg@example.test");

    // 1. Use the template: scan the filled-in paper copy.
    await nav(phone, "Form templates");
    await phone.locator(".template-table tbody tr").filter({ hasText: "Request Slip" }).getByRole("button", { name: "Use template" }).click();
    const dialog = phone.getByRole("dialog");
    await dialog.getByRole("heading", { name: "Use template: Request Slip" }).waitFor();
    await dialog.getByRole("button", { name: /^Scan the paper copy/ }).waitFor();
    await dialog.getByRole("button", { name: /^Upload the filled-in file/ }).waitFor();
    await shot(phone, "00-phone-use-template");
    assert.equal(await dialog.getByRole("combobox", { name: "Form template (optional)" }).inputValue(), "Request Slip");
    await scanInto(phone, fixture("request-slip-filled.jpg"), "Request slip Maria Santos");
    await dialog.locator(".code-check.ok").getByText("F-AQA-QAS-022").waitFor();
    // The scanned PDF can be previewed before filing; the form stays open.
    await phone.getByRole("button", { name: "Preview file before saving" }).click();
    const pending = phone.getByRole("dialog").filter({ hasText: "Preview before saving" });
    await pending.locator("canvas").first().waitFor();
    await shot(phone, "00b-phone-scan-preview");
    await phone.keyboard.press("Escape");
    await pending.waitFor({ state: "hidden" });
    await dialog.getByRole("heading", { name: "Use template: Request Slip" }).waitFor();
    const fill = dialog.locator(".template-fill");
    await fill.getByText("Fill in the digital form").waitFor();
    assert.equal(await fill.getByLabel("Date requested").inputValue(), "October 6, 2026");
    await fill.getByLabel("Name", { exact: true }).fill("Maria Santos");
    await fill.getByLabel("Purpose").fill("Transcript of Records");
    await fill.getByLabel("Document requested (row 1)").fill("Transcript of Records");
    await fill.getByLabel("Copies (row 1)").fill("2");
    // The filled-in template, previewed before filing.
    await fill.getByRole("button", { name: "Preview filled-in form" }).click();
    const filledPreview = phone.getByRole("dialog").filter({ hasText: "Preview before saving" });
    const frame = filledPreview.frameLocator('iframe[title="Word document preview"]');
    await frame.getByText("Maria Santos").first().waitFor();
    await frame.getByText("Transcript of Records").first().waitFor();
    await shot(phone, "01b-phone-filled-preview");
    await filledPreview.getByRole("button", { name: "Close preview" }).click();
    await filledPreview.waitFor({ state: "hidden" });
    await fill.scrollIntoViewIfNeeded();
    await shot(phone, "01-phone-fill");
    await dialog.getByRole("button", { name: "File document", exact: true }).click();
    await dialog.waitFor({ state: "hidden" });
    console.log("phone: template used, scan read, values reviewed, filed");

    // 2. Both files on the document; the filled-in form previews on the phone.
    await nav(phone, "All documents");
    await phone.getByRole("button", { name: /^View Request slip/ }).first().click();
    const filledLink = phone.getByRole("button", { name: "Request slip (filled from scan).docx" }).first();
    await filledLink.waitFor();
    await filledLink.click();
    await phone
      .getByRole("dialog")
      .frameLocator('iframe[title="Word document preview"]')
      .getByText("Maria Santos", { exact: false })
      .first()
      .waitFor();
    await phone.waitForTimeout(800);
    await shot(phone, "02-phone-filled-preview");
    await phone.getByRole("button", { name: "Close", exact: true }).click();
    await phone.getByRole("button", { name: "Close document details" }).click().catch(() => {});
    console.log("phone: filled-in form kept next to the scan and previews");

    // 3. A copy of a different form is blocked for staff.
    await nav(phone, "Form templates");
    await phone.locator(".template-table tbody tr").filter({ hasText: "Request Slip" }).getByRole("button", { name: "Use template" }).click();
    await scanInto(phone, fixture("request-slip-other-form.jpg"), "Wrong form");
    await dialog.locator(".code-check.bad").getByText(/This copy shows F-AQA-INS-006, not F-AQA-QAS-022/).waitFor();
    assert.equal(await dialog.getByRole("button", { name: "File document", exact: true }).isDisabled(), true);
    assert.equal(await dialog.locator(".code-check.bad .checkbox").count(), 0, "staff cannot override");
    await dialog.locator(".code-check.bad").scrollIntoViewIfNeeded();
    await shot(phone, "03-phone-blocked");
    await dialog.getByRole("button", { name: "Cancel" }).click();
    phone.once("dialog", (d) => d.accept());
    console.log("phone: other form blocked");

    // 4. The DCO on the desktop can override, and it is recorded.
    await nav(desktop, "All documents");
    await desktop.getByRole("button", { name: "File document", exact: true }).first().click();
    const dd = desktop.getByRole("dialog");
    await app.evaluate(({ dialog: d }, f) => {
      d.showOpenDialog = async () => ({ canceled: false, filePaths: [f] });
    }, fixture("request-slip-other-form.jpg"));
    await dd.getByRole("button", { name: "Choose a document file" }).click();
    await dd.locator(".doc-reading").getByText("F-AQA-INS-006", { exact: true }).waitFor();
    const tpl = dd.getByRole("combobox", { name: "Form template (optional)" });
    await tpl.click();
    await tpl.fill("Request Slip");
    await desktop.getByRole("option", { name: /Request Slip/ }).click();
    const office = dd.getByRole("combobox", { name: "Filing office" });
    await office.click();
    await office.fill("REG");
    await desktop.getByRole("option", { name: /REG/ }).first().click();
    await dd.locator(".code-check.bad").waitFor();
    assert.equal(await dd.getByRole("button", { name: "File document", exact: true }).isDisabled(), true);
    await dd.getByLabel(/File it anyway \(DCO\)/).check();
    await dd.getByLabel("Document title", { exact: true }).fill("Wrong form kept on record");
    await shot(desktop, "04-dco-override");
    await dd.getByRole("button", { name: "File document", exact: true }).click();
    await dd.waitFor({ state: "hidden" });
    console.log("desktop: DCO override filed and recorded");

    // 5. On the computer, scan with a phone through a QR code.
    await nav(desktop, "Form templates");
    await desktop
      .locator(".template-table tbody tr")
      .filter({ hasText: "Request Slip" })
      .getByRole("button", { name: "Use template" })
      .click();
    const laptop = desktop.getByRole("dialog");
    await laptop.getByRole("button", { name: /^Scan the paper copy with your phone/ }).click();
    await laptop.getByRole("img", { name: "QR code to open the scan page on a phone" }).waitFor();
    await laptop.getByText("Waiting for the phone…").waitFor();
    const address = (await laptop.locator(".phone-scan-link").innerText()).replace(/^.*?: /, "").trim();
    assert.match(address, /\/\?scan=[\w-]{20,}$/);
    await shot(desktop, "05-desktop-qr");
    const phone2 = await browser.newPage({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    phone2.setDefaultTimeout(60000);
    await phone2.goto(address);
    await phone2.getByRole("heading", { name: "Scan: Request Slip" }).waitFor();
    await laptop.getByText("Phone connected. Waiting for the scanned pages…").waitFor();
    await phone2.getByLabel("Choose document photos").setInputFiles(fixture("request-slip-filled.jpg"));
    await phone2.getByLabel("PDF file name").fill("Request slip from phone");
    await phone2.getByRole("button", { name: "Send to the computer" }).click();
    await phone2.getByText("Sent to the computer").waitFor();
    await shot(phone2, "06-phone-sent");
    // The scan arrives in the computer's form: checked, read, previewable.
    await laptop.getByText("Request slip from phone.pdf").waitFor();
    await laptop.locator(".code-check.ok").waitFor();
    await laptop.locator(".template-fill").getByText("Fill in the digital form").waitFor();
    await laptop.getByLabel("Name", { exact: true }).fill("Maria Santos");
    await laptop.getByRole("button", { name: "Preview file before saving" }).click();
    const pendingScan = desktop.getByRole("dialog").filter({ hasText: "Preview before saving" });
    await pendingScan.locator("canvas").first().waitFor();
    await pendingScan.getByRole("button", { name: "Close preview" }).click();
    const office2 = laptop.getByRole("combobox", { name: "Filing office" });
    await office2.click();
    await office2.fill("REG");
    await desktop.getByRole("option", { name: /REG/ }).first().click();
    await laptop.locator(".template-fill").scrollIntoViewIfNeeded();
    await shot(desktop, "07-desktop-received");
    await laptop.getByRole("button", { name: "File document", exact: true }).click();
    await laptop.waitFor({ state: "hidden" });
    // The link was single-use.
    await phone2.reload();
    await phone2.getByText("Sent to the computer").waitFor();
    console.log("desktop + phone: QR hand-off scanned on the phone, filed on the computer");
  } finally {
    await browser?.close();
    await app.close();
  }
  const check = new Store(path.join(profile, "workspace"));
  try {
    const rows = check.all(
      "SELECT d.title, d.office_id, f.original_name file, ff.original_name filled FROM documents d JOIN revisions r ON r.document_id=d.id JOIN files f ON f.id=r.file_id LEFT JOIN files ff ON ff.id=r.filled_file_id ORDER BY d.created_at",
    );
    assert.deepEqual(rows.map((r) => [r.office_id, r.file, r.filled]), [
      ["REG", "Request slip Maria Santos.pdf", "Request slip (filled from scan).docx"],
      ["REG", "request-slip-other-form.jpg", null],
      ["REG", "Request slip from phone.pdf", "Request slip (filled from scan).docx"],
    ]);
    assert.equal(check.one("SELECT COUNT(*) n FROM audit WHERE action='Form code check overridden'").n, 1);
  } finally {
    check.close();
  }
  console.log("PASS: templates used from a phone scan fill in the form; other forms are blocked; DCO overrides are recorded.");
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
