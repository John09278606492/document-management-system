const { _electron: electron } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-ui-"));
const fixture = path.join(testDir, "Faculty development plan.txt");
fs.writeFileSync(
  fixture,
  "BISU BALILIHAN CAMPUS\nFaculty development plan\n\nTraining and professional development priorities for the academic year.\n\nThis is an isolated verification fixture, not a production record.",
);
const env = {
  ...process.env,
  DMS_DATA_DIR: path.join(testDir, "profile"),
  DMS_PORTAL_PORT: "0",
};
delete env.ELECTRON_RUN_AS_NODE;
// Every choice field is a searchable combobox: type, then pick the result.
async function choose(scope, label, text) {
  const field = scope.getByRole("combobox", { name: label, exact: true });
  await field.click();
  await field.fill(text);
  await field
    .page()
    .getByRole("option", { name: new RegExp(text) })
    .first()
    .click();
}
(async () => {
  let app;
  const errors = [];
  try {
    app = await electron.launch({
      args: [appPath],
      env,
      executablePath: process.env.DMS_ELECTRON_PATH || undefined,
    });
    const page = await app.firstWindow();
    page.on("pageerror", (e) => errors.push(e.message));
    await page
      .getByRole("heading", { name: "Create your workspace" })
      .waitFor();
    await page.screenshot({ path: path.join(output, "01-setup.png") });
    console.log("First-run setup rendered");
    await page
      .getByLabel("Full name", { exact: true })
      .fill("Campus Records Officer");
    await page
      .getByLabel("Email address", { exact: true })
      .fill("dco@example.test");
    await page
      .getByLabel("Password", { exact: true })
      .fill("Verification-2026");
    await page
      .getByLabel("Confirm password", { exact: true })
      .fill("Verification-2026");
    await page
      .getByRole("button", { name: "Create workspace", exact: true })
      .click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
    await page.screenshot({ path: path.join(output, "02-overview-empty.png") });
    await app.evaluate(({ dialog }, file) => {
      dialog.showOpenDialog = async () => ({
        canceled: false,
        filePaths: [file],
      });
    }, fixture);
    await page
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await page.getByRole("button", { name: "Choose a document file" }).click();
    await choose(page, "Filing office", "CCIS");
    await page
      .getByLabel("Description / searchable keywords (optional)")
      .fill("Faculty development, instruction, training");
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    await page
      .getByRole("button", { name: /Faculty development plan/ })
      .first()
      .click();
    await page
      .getByRole("heading", { name: "Faculty development plan", exact: true })
      .waitFor();
    console.log("Filed through UI with native picker, details opened");
    await page
      .getByRole("button", { name: "Preview document", exact: true })
      .click();
    await page
      .getByRole("dialog")
      .getByText("BISU BALILIHAN CAMPUS", { exact: false })
      .waitFor();
    await page.screenshot({ path: path.join(output, "03-preview.png") });
    await page
      .getByRole("button", { name: "Close dialog", exact: true })
      .click();
    await page.getByRole("button", { name: "Approve", exact: true }).click();
    await page.getByRole("button", { name: "Confirm", exact: true }).click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    await page
      .getByRole("button", { name: "Add revision", exact: true })
      .click();
    await page.getByRole("button", { name: "Choose a document file" }).click();
    await page
      .getByLabel("What changed?")
      .fill("Reviewed the training schedule.");
    await page
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    await page.getByText("Version 2", { exact: false }).waitFor();
    console.log("Approval and revision workflow passed");
    await page.getByRole("button", { name: "Close document details" }).click();
    await page
      .getByRole("button", { name: /All documents/ })
      .first()
      .click();
    await page
      .getByRole("heading", { name: "All documents", exact: true })
      .waitFor();
    await page.screenshot({ path: path.join(output, "04-documents.png") });
    for (const [nav, heading] of [
      ["Received documents", "Received documents"],
      ["Document requests", "Document requests"],
      ["Retention & archive", "Retention & archive"],
      ["Offices", "Campus offices"],
      ["Form templates", "Form templates"],
      ["User management", "User management"],
      ["Activity log", "Activity log"],
      ["Settings & backup", "Settings & backup"],
    ]) {
      await page
        .getByRole("navigation")
        .getByRole("button", { name: new RegExp(nav) })
        .click();
      await page.getByRole("heading", { name: heading, exact: true }).waitFor();
    }
    // Exercise each administration form using the real renderer and IPC.
    await page
      .getByRole("navigation")
      .getByRole("button", { name: "Form templates", exact: true })
      .click();
    await page
      .getByRole("button", { name: "Add template", exact: true })
      .click();
    await page
      .getByLabel("Template name", { exact: true })
      .fill("Faculty planning form");
    await choose(page, "Available to", "CCIS");
    await page.getByLabel("Registered form code").fill("F-AQA-CCIS-001");
    await page
      .getByLabel("Matching keywords (comma separated)")
      .fill("faculty, development");
    await page.getByLabel("Retention (years)", { exact: true }).fill("3");
    // A template is its blank form: the file is required.
    await app.evaluate(({ dialog }, file) => {
      dialog.showOpenDialog = async () => ({
        canceled: false,
        filePaths: [file],
      });
    }, path.join(__dirname, "../tests/fixtures/preview.docx"));
    await page
      .getByRole("button", { name: "Choose the blank form file" })
      .click();
    await page.getByText("preview.docx").first().waitFor();
    await page
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    await page
      .locator(".template-name", { hasText: /^Faculty Planning Form$/ })
      .waitFor();
    await page
      .getByRole("navigation")
      .getByRole("button", { name: "User management", exact: true })
      .click();
    await page.getByRole("button", { name: "Add user", exact: true }).click();
    await page
      .getByLabel("Full name", { exact: true })
      .fill("HR Office Administrator");
    await page
      .getByLabel("Email address", { exact: true })
      .fill("hr@example.test");
    await choose(page, "Access role", "Office administrator");
    await choose(page, "Assigned office", "HRM");
    await page
      .getByLabel("Initial password", { exact: true })
      .fill("Verification-2026");
    await page
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    await page
      .getByRole("navigation")
      .getByRole("button", { name: /Document requests/ })
      .click();
    await page
      .getByRole("button", { name: "New request", exact: true })
      .click();
    await page
      .getByLabel("Request title", { exact: true })
      .fill("Faculty plan for review");
    await page.getByRole("combobox", { name: "Request from" }).fill("CCIS");
    await page.getByRole("option", { name: /CCIS/ }).click();
    await page
      .getByLabel("What do you need?", { exact: true })
      .fill("Provide the latest faculty development plan.");
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "Create request", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    await page
      .getByRole("button", { name: "Fulfill request", exact: true })
      .click();
    const { id: documentId, title: documentTitle } = (
      await page.evaluate(() => window.dms.call("state"))
    ).value.documents[0];
    await choose(page, "Document to deliver", documentTitle);
    await page
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    assert.equal(
      (await page.evaluate(() => window.dms.call("state"))).value.requests[0]
        .status,
      "fulfilled",
    );
    // Test native export and complete backup/restore against disposable paths.
    const registerPath = path.join(testDir, "register.csv");
    await app.evaluate(({ dialog }, file) => {
      dialog.showSaveDialog = async () => ({ canceled: false, filePath: file });
    }, registerPath);
    const exportResult = await page.evaluate(() => window.dms.exportRegister());
    assert.ok(exportResult.ok, exportResult.error);
    assert.match(
      fs.readFileSync(registerPath, "utf8"),
      /Faculty development plan/,
    );
    await app.evaluate(({ dialog }, folder) => {
      dialog.showOpenDialog = async () => ({
        canceled: false,
        filePaths: [folder],
      });
    }, testDir);
    const backup = await page.evaluate(() => window.dms.backup());
    assert.ok(backup.ok, backup.error);
    assert.ok(fs.existsSync(path.join(backup.value, "manifest.json")));
    const archived = await page.evaluate(
      (id) => window.dms.call("setStatus", { id, status: "archived" }),
      documentId,
    );
    assert.ok(archived.ok, archived.error);
    await app.evaluate(({ dialog }, folder) => {
      dialog.showOpenDialog = async () => ({
        canceled: false,
        filePaths: [folder],
      });
      dialog.showMessageBox = async () => ({ response: 1 });
    }, backup.value);
    const restored = await page.evaluate(() => window.dms.restore());
    assert.ok(restored.ok, restored.error);
    assert.ok(fs.existsSync(restored.value.recovery));
    const login = await page.evaluate(() =>
      window.dms.call("login", {
        email: "dco@example.test",
        password: "Verification-2026",
      }),
    );
    assert.ok(login.ok, login.error);
    await page
      .getByRole("button", { name: "Refresh workspace", exact: true })
      .click();
    const afterRestore = (await page.evaluate(() => window.dms.call("state")))
      .value;
    assert.equal(afterRestore.documents[0].status, "pending");
    assert.equal(afterRestore.requests[0].status, "fulfilled");
    assert.equal(afterRestore.templates.length, 1);
    assert.equal(afterRestore.users.length, 2);
    console.log(
      "Template, user, request fulfillment, CSV export, and full backup/restore passed",
    );
    await page
      .getByRole("navigation")
      .getByRole("button", { name: "Offices", exact: true })
      .click();
    await page.screenshot({ path: path.join(output, "05-offices.png") });
    await page
      .getByRole("navigation")
      .getByRole("button", { name: "Overview", exact: true })
      .click();
    await page.screenshot({ path: path.join(output, "06-overview.png") });
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setSize(1024, 768),
    );
    await page.screenshot({ path: path.join(output, "07-compact.png") });
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth > window.innerWidth,
    );
    assert.equal(overflow, false, "No horizontal overflow at compact size");
    const state = await page.evaluate(() => window.dms.call("state"));
    assert.equal(state.value.documents.length, 1);
    assert.equal(state.value.documents[0].version, 2);
    assert.equal(state.value.documents[0].status, "pending");
    const bridge = await page.evaluate(() => ({
      node: typeof window.require,
      process: typeof window.process,
    }));
    assert.deepEqual(bridge, { node: "undefined", process: "undefined" });
    assert.equal(errors.length, 0, errors.join("\n"));
    console.log(
      "All pages, compact layout, IPC, persistence, and renderer isolation passed",
    );
    fs.writeFileSync(
      path.join(output, "smoke-result.json"),
      JSON.stringify(
        {
          passed: true,
          errors,
          dataDirectory: testDir,
          documents: state.value.documents.length,
          version: state.value.documents[0].version,
        },
        null,
        2,
      ),
    );
  } catch (e) {
    if (app) {
      const pages = await app.windows();
      if (pages[0]) {
        await pages[0].screenshot({ path: path.join(output, "failure.png") });
        console.error(
          (await pages[0].locator("body").innerText()).slice(-5000),
        );
      }
    }
    throw e;
  } finally {
    if (app) await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
