// Reports through the real UI: the DCO previews the document register (BISU
// header, groups, totals), regroups it, switches report, and saves PDF and
// Excel files; a CCIS administrator in a browser sees only CCIS and downloads
// the PDF. Disposable workspace.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { PDFDocument } = require("pdf-lib");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-reports-ui-"));
const profile = path.join(root, "profile");
const password = "Reports-check-2026";
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
const shot = (page, name) => page.screenshot({ path: path.join(output, `reports-${name}.png`) });

async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
const nav = (page, name) => page.getByRole("navigation").getByRole("button", { name }).click();

(async () => {
  const store = new Store(path.join(profile, "workspace"));
  store.setup({ name: "Records Officer", email: "dco@example.test", password });
  store.saveUser({ name: "CCIS admin", email: "ccis@example.test", password, role: "admin", office_id: "CCIS" });
  const file = path.join(root, "memo.txt");
  fs.writeFileSync(file, "memo");
  const titles = [["Faculty load 1st sem", "CCIS"], ["Class schedule", "CCIS"], ["Grade sheets", "CCIS"], ["Payroll October", "HRM"], ["Leave applications", "HRM"], ["Clearance forms", "REG"]];
  const ids = titles.map(([title, office]) => store.createDocument({ title, office_id: office }, file));
  store.setStatus({ id: ids[3], status: "approved" });
  store.requestRevision({ id: ids[0], items: [{ text: "Correct the total units" }] });
  store.close();

  const app = await electron.launch({ args: [appPath], env, executablePath: process.env.DMS_ELECTRON_PATH || undefined });
  let browser;
  try {
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(30000);
    await signIn(desktop, "dco@example.test");
    await nav(desktop, "Reports");
    await desktop.getByRole("heading", { name: "Reports", exact: true }).waitFor();
    const frame = desktop.frameLocator('iframe[title="Report preview"]');
    await frame.getByText("BOHOL ISLAND STATE UNIVERSITY").waitFor();
    await frame.getByText("Balance | Integrity | Stewardship | Uprightness").waitFor();
    await frame.getByText("Document register", { exact: true }).waitFor();
    await frame.locator("tr.group").first().waitFor();
    assert.deepEqual(await frame.locator("tr.group td").allInnerTexts(), [
      "CCIS — College of Computing and Information Sciences (3)",
      "HRM — Human Resource Management (2)",
      "REG — Registration Services (1)",
    ]);
    await frame.getByText("6 documents").waitFor();
    await desktop.getByText("6 records · preview").waitFor();
    await shot(desktop, "01-register");

    // Regroup by status.
    const group = desktop.getByRole("combobox", { name: "Group by" });
    await group.click();
    await desktop.getByRole("option", { name: "Status", exact: true }).click();
    await frame.locator("tr.group td").filter({ hasText: "Needs revision (1)" }).waitFor();

    // Another report: the summary by office and status.
    await desktop.getByRole("radio", { name: /Documents by office and status/ }).click();
    await frame.getByText("Documents by office and status", { exact: true }).waitFor();
    await frame.locator("tr.total").waitFor();
    assert.match(await frame.locator("tr.total").innerText(), /Total\s+4\s+1\s+1\s+0\s+6/);
    await shot(desktop, "02-status-summary");

    // Save as PDF and as Excel.
    const pdfPath = path.join(root, "status.pdf");
    const xlsxPath = path.join(root, "status.xlsx");
    await app.evaluate(({ dialog }, target) => {
      dialog.showSaveDialog = async () => ({ canceled: false, filePath: target });
    }, pdfPath);
    await desktop.getByRole("button", { name: "Save as PDF" }).click();
    await desktop.getByText("Report saved as PDF.").waitFor();
    const pdf = await PDFDocument.load(fs.readFileSync(pdfPath));
    fs.copyFileSync(pdfPath, path.join(output, "reports-status.pdf"));
    assert.ok(pdf.getPageCount() >= 1);
    assert.equal(fs.readFileSync(pdfPath).subarray(0, 5).toString(), "%PDF-");
    await app.evaluate(({ dialog }, target) => {
      dialog.showSaveDialog = async () => ({ canceled: false, filePath: target });
    }, xlsxPath);
    await desktop.getByRole("button", { name: "Excel", exact: true }).click();
    await desktop.getByText("Report saved as Excel.").waitFor();
    assert.equal(fs.readFileSync(xlsxPath).subarray(0, 2).toString(), "PK");
    console.log(`desktop: register and summary previewed; PDF (${pdf.getPageCount()} page) and Excel saved`);

    // A CCIS administrator in a browser: own office only, PDF download.
    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const office = await browser.newPage({ viewport: { width: 1366, height: 900 }, acceptDownloads: true });
    office.setDefaultTimeout(30000);
    await office.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(office, "ccis@example.test");
    await nav(office, "Reports");
    const officeFrame = office.frameLocator('iframe[title="Report preview"]');
    await officeFrame.getByText("Office of the College of Computing", { exact: false }).or(officeFrame.getByText("College of Computing and Information Sciences", { exact: true })).first().waitFor();
    assert.deepEqual(await officeFrame.locator("tr.group td").allInnerTexts(), ["CCIS — College of Computing and Information Sciences (3)"]);
    assert.equal(await office.getByRole("combobox", { name: "Office" }).count(), 0, "administrators can't pick another office");
    await shot(office, "03-office-admin");
    const download = office.waitForEvent("download");
    await office.getByRole("button", { name: "Save as PDF" }).click();
    const saved = await (await download).path();
    assert.equal(fs.readFileSync(saved).subarray(0, 5).toString(), "%PDF-");
    console.log("browser: CCIS administrator saw CCIS only and downloaded the PDF");
  } finally {
    await browser?.close();
    await app.close();
  }
  console.log("PASS: reports preview in the system with the BISU header, groups and totals, and save as PDF and Excel.");
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
