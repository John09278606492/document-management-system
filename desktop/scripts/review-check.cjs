// Revision requests through the real UI. The DCO (desktop) sends a document
// back with a box drawn on page 1 and a general change; the CCIS staff member
// (browser) sees them on the document, uploads a revision ticking the fixed
// change; the DCO sees the fix to check, and approval closes the round.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { PDFDocument, StandardFonts } = require("pdf-lib");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-review-ui-"));
const profile = path.join(root, "profile");
const password = "Review-check-2026";
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
const shot = (page, name) => page.screenshot({ path: path.join(output, `review-${name}.png`) });

async function pdf(file, lines) {
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  lines.forEach((t, i) => page.drawText(t, { x: 60, y: 760 - i * 26, size: 13, font }));
  fs.writeFileSync(file, await doc.save());
}
async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
const panel = (page) => page.getByRole("complementary", { name: "Document details" });
const nav = (page, name) => page.getByRole("navigation").getByRole("button", { name }).click();
const openDoc = async (page, title) => {
  await nav(page, "All documents");
  await page.getByRole("button", { name: new RegExp(`^View ${title}`) }).first().click();
};

(async () => {
  const v1 = path.join(root, "Faculty load v1.pdf");
  const v2 = path.join(root, "Faculty load v2.pdf");
  await pdf(v1, ["FACULTY LOAD", "Instructor: Juan Dela Cruz", "Total units: 21", "Approved by: ________"]);
  await pdf(v2, ["FACULTY LOAD", "Instructor: Juan Dela Cruz", "Total units: 24", "Approved by: ________"]);
  const store = new Store(path.join(profile, "workspace"));
  store.setup({ name: "Records Officer", email: "dco@example.test", password });
  store.saveUser({ name: "CCIS staff", email: "staff@example.test", password, role: "staff", office_id: "CCIS" });
  store.logout();
  store.login({ email: "staff@example.test", password });
  store.createDocument({ title: "Faculty load", office_id: "CCIS" }, v1);
  store.close();

  const app = await electron.launch({ args: [appPath], env, executablePath: process.env.DMS_ELECTRON_PATH || undefined });
  let browser;
  try {
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(30000);
    await signIn(desktop, "dco@example.test");

    // 1. The DCO marks what to revise.
    await openDoc(desktop, "Faculty load");
    await panel(desktop).getByRole("button", { name: "Needs revision", exact: true }).click();
    const review = desktop.getByRole("dialog");
    const layer = review.locator('.pdf-page-slot[data-page="1"] .annot-layer.drawing');
    await layer.waitFor();
    await review.locator('.pdf-page-slot[data-page="1"] canvas').waitFor();
    await desktop.waitForTimeout(600);
    const box = await layer.boundingBox();
    // Around the "Total units" line (third line from the top).
    await desktop.mouse.move(box.x + box.width * 0.08, box.y + box.height * 0.135);
    await desktop.mouse.down();
    await desktop.mouse.move(box.x + box.width * 0.45, box.y + box.height * 0.165, { steps: 8 });
    await desktop.mouse.up();
    const change1 = review.getByLabel("What needs to be revised (change 1)");
    await change1.waitFor();
    assert.equal(await change1.evaluate((el) => el === document.activeElement), true, "focus moves to the new change");
    await change1.fill("Total units should be 24, not 21.");
    await review.getByRole("button", { name: "Add a general change" }).click();
    await review.getByLabel("Where is change 2?").fill("Approval line");
    await review.getByLabel("What needs to be revised (change 2)").fill("Have the dean sign the approval line.");
    await shot(desktop, "01-mark-changes");
    await review.getByRole("button", { name: "Send back for revision (2)" }).click();
    await review.waitFor({ state: "hidden" });
    const changes = desktop.locator(".changes-section");
    await changes.getByText("Total units should be 24, not 21.").waitFor();
    await changes.getByText("Approval line · requested by Records Officer on v1").waitFor();
    console.log("desktop: DCO sent the document back with a marked part and a general change");

    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const office = await browser.newPage({ viewport: { width: 1366, height: 900 } });
    office.setDefaultTimeout(30000);
    await office.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(office, "staff@example.test");

    // 2. The uploader sees what to revise, on the document.
    await nav(office, "All documents");
    await office.getByText("2 requested changes to make").waitFor();
    await office.getByRole("button", { name: /^View Faculty load/ }).first().click();
    await office.getByRole("button", { name: "Show change 1 on the document" }).click();
    const viewer = office.getByRole("dialog");
    await viewer.locator(".marks-legend").getByText("Total units should be 24, not 21.").waitFor();
    await viewer.locator('.pdf-page-slot[data-page="1"] .annot-box.open').waitFor();
    await office.waitForTimeout(500);
    await shot(office, "02-uploader-sees-marks");
    await viewer.getByRole("button", { name: "Close", exact: true }).click();

    // 3. A new revision, saying what it fixes.
    await panel(office).getByRole("button", { name: "Add revision" }).click();
    const rev = office.getByRole("dialog");
    const chooser = office.waitForEvent("filechooser");
    await rev.getByRole("button", { name: /^(Choose a document file|Upload the filled-in file)/ }).click();
    await (await chooser).setFiles(v2);
    await rev.getByText("Faculty load v2.pdf").waitFor();
    await rev.getByRole("checkbox", { name: /Total units should be 24/ }).check();
    await rev.getByLabel("What you changed for 1").fill("Corrected the total to 24 units.");
    await rev.getByLabel("What changed?").fill("Corrected total units");
    await shot(office, "03-revision-fixes");
    await rev.getByRole("button", { name: "Save changes", exact: true }).click();
    await rev.waitFor({ state: "hidden" });
    console.log("browser: uploader saw the marks and uploaded a revision fixing change 1");

    // 4. The DCO checks the fix; approval closes the round.
    await desktop.getByRole("button", { name: "Close document details" }).click().catch(() => {});
    await openDoc(desktop, "Faculty load");
    await changes.getByText("Fixed in v2: “Corrected the total to 24 units.”").waitFor();
    await panel(desktop).getByRole("button", { name: "Needs revision", exact: true }).click();
    await review.getByText("Fixed in the latest revision: check them").waitFor();
    await review.getByText("Uploader: “Corrected the total to 24 units.”").waitFor();
    await shot(desktop, "04-check-fix");
    await review.getByRole("button", { name: "Cancel" }).click();
    await panel(desktop).getByRole("button", { name: "Approve", exact: true }).click();
    await desktop.getByRole("dialog").getByRole("button", { name: "Confirm" }).click();
    await changes.getByText("All requested changes are closed.").waitFor();
    console.log("desktop: fix checked; approval closed the round");
  } finally {
    await browser?.close();
    await app.close();
  }
  const check = new Store(path.join(profile, "workspace"));
  try {
    assert.deepEqual(check.all("SELECT number, status, page FROM revision_items ORDER BY number").map((r) => [r.number, r.status, r.page]), [
      [1, "accepted", 1],
      [2, "waived", null],
    ]);
    const marked = check.one("SELECT x, y, w, h FROM revision_items WHERE number=1");
    assert.ok(marked.w > 0.3 && marked.w < 0.42 && marked.h > 0.02 && marked.h < 0.05, JSON.stringify(marked));
  } finally {
    check.close();
  }
  console.log("PASS: revisions say what to change and where; fixes are tracked to approval.");
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
