const { _electron: electron, chromium } = require("playwright");
const { Store } = require("../electron/store.cjs");
const fs = require("node:fs"),
  path = require("node:path"),
  os = require("node:os"),
  assert = require("node:assert/strict");
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-lan-smoke-")),
  appPath = path.resolve(__dirname, "..");
const profile = path.join(root, "profile"),
  output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const store = new Store(path.join(profile, "workspace"));
const password = "Portal-smoke-2026";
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
store.setup({
  name: "Document Control Officer",
  email: "dco@example.test",
  password,
});
store.saveUser({
  name: "CCIS administrator",
  email: "ccis@example.test",
  password,
  role: "admin",
  office_id: "CCIS",
});
store.saveUser({
  name: "HR administrator",
  email: "hr@example.test",
  password,
  role: "admin",
  office_id: "HRM",
});
store.saveTemplate(
  {
    name: "Office request",
    office_id: "CCIS",
    form_code: "CCIS-REQ",
    keywords: "request",
    retention_years: 5,
  },
  path.join(__dirname, "../tests/fixtures/preview.docx"),
);
store.close();
const fixture = path.join(root, "LAN faculty memo.txt");
fs.writeFileSync(fixture, "Faculty memo uploaded from the office web portal.");
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
async function login(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
(async () => {
  let app, browser;
  const errors = [];
  try {
    app = await electron.launch({
      args: [appPath],
      env,
      executablePath: process.env.DMS_ELECTRON_PATH || undefined,
    });
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(20000);
    desktop.on("pageerror", (e) => errors.push(e.message));
    await login(desktop, "dco@example.test");
    await desktop
      .getByRole("navigation")
      .getByRole("button", { name: "Office web portal", exact: true })
      .click();
    await desktop.getByText("Running", { exact: true }).waitFor();
    const status = await desktop.evaluate(() => window.dms.serverStatus());
    assert.ok(status.value.running);
    await desktop.screenshot({
      path: path.join(output, "10-main-server-portal.png"),
    });
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const ccis = await browser.newContext({
        viewport: { width: 1365, height: 900 },
      }),
      hr = await browser.newContext({ viewport: { width: 1280, height: 850 } });
    const office = await ccis.newPage(),
      other = await hr.newPage();
    office.setDefaultTimeout(20000);
    other.setDefaultTimeout(20000);
    office.on("pageerror", (e) => errors.push(e.message));
    other.on("pageerror", (e) => errors.push(e.message));
    const base = `http://127.0.0.1:${status.value.port}`;
    const applicant = await browser.newPage();
    applicant.on("pageerror", (e) => errors.push(e.message));
    await applicant.goto(base);
    await applicant
      .getByRole("button", { name: "Create an office account" })
      .click();
    const registration = applicant.getByRole("dialog");
    await registration
      .getByLabel("Full name", { exact: true })
      .fill("New office member");
    await registration
      .getByLabel("Email address", { exact: true })
      .fill("applicant@example.test");
    await choose(registration, "Office", "CCIS");
    await registration.getByLabel("Password", { exact: true }).fill(password);
    await registration
      .getByLabel("Confirm password", { exact: true })
      .fill(password);
    await registration
      .getByRole("button", { name: "Submit registration" })
      .click();
    await registration
      .getByRole("heading", { name: "Registration submitted" })
      .waitFor();
    await applicant.screenshot({
      path: path.join(output, "14-registration-pending.png"),
    });
    await registration.getByRole("button", { name: "Back to sign in" }).click();
    await applicant
      .getByLabel("Email address", { exact: true })
      .fill("applicant@example.test");
    await applicant.getByLabel("Password", { exact: true }).fill(password);
    await applicant
      .getByRole("button", { name: "Sign in", exact: true })
      .click();
    await applicant
      .getByRole("alert")
      .filter({ hasText: "awaiting approval" })
      .waitFor();
    await desktop
      .getByRole("navigation")
      .getByRole("button", { name: "User management", exact: true })
      .click();
    const row = desktop
      .getByRole("row")
      .filter({ hasText: "applicant@example.test" });
    await row
      .getByRole("button", { name: "Approve", exact: true })
      .waitFor({ timeout: 20000 });
    await desktop.screenshot({
      path: path.join(output, "15-registration-review.png"),
    });
    await row.getByRole("button", { name: "Approve", exact: true }).click();
    await desktop
      .getByRole("dialog")
      .getByRole("button", { name: "Confirm", exact: true })
      .click();
    await desktop.getByRole("dialog").waitFor({ state: "hidden" });
    await login(applicant, "applicant@example.test");
    await applicant.close();
    await office.goto(base);
    await other.goto(base);
    await Promise.all([
      login(office, "ccis@example.test"),
      login(other, "hr@example.test"),
    ]);
    await office
      .getByRole("navigation")
      .getByRole("button", { name: /Document requests/ })
      .click();
    await office
      .getByRole("button", { name: "New request", exact: true })
      .click();
    await office
      .getByLabel("Request title", { exact: true })
      .fill("Office-to-office HR report");
    await office.getByRole("combobox", { name: "Request from" }).fill("HRM");
    await office.getByRole("option", { name: /HRM/ }).click();
    await office
      .getByLabel("What do you need?", { exact: true })
      .fill("Please provide the HR report to CCIS.");
    await office
      .getByRole("button", { name: "Create request", exact: true })
      .click();
    await office.getByRole("dialog").waitFor({ state: "hidden" });
    await other
      .getByRole("navigation")
      .getByRole("button", { name: /Document requests/ })
      .click();
    await other
      .getByText("Office-to-office HR report", { exact: true })
      .waitFor();
    await other
      .getByRole("button", { name: "Fulfill request", exact: true })
      .waitFor();
    await other.screenshot({
      path: path.join(output, "21-office-to-office-request.png"),
    });
    await office
      .getByRole("navigation")
      .getByRole("button", { name: "Overview", exact: true })
      .click();
    await other
      .getByRole("navigation")
      .getByRole("button", { name: "Overview", exact: true })
      .click();
    assert.equal(
      await office
        .getByRole("navigation")
        .getByRole("button", { name: "Offices", exact: true })
        .count(),
      0,
    );
    assert.equal(
      await office
        .getByRole("navigation")
        .getByRole("button", { name: "User management", exact: true })
        .count(),
      0,
    );
    // An office administrator adds their own staff; no DCO approval step.
    await office
      .getByRole("navigation")
      .getByRole("button", { name: "Office staff", exact: true })
      .click();
    await office
      .getByRole("button", { name: "Add staff member", exact: true })
      .first()
      .click();
    const staffDialog = office.getByRole("dialog");
    assert.equal(
      await staffDialog
        .getByRole("combobox", { name: "Access role", exact: true })
        .count(),
      0,
    );
    assert.match(
      await staffDialog
        .getByLabel("Assigned office", { exact: true })
        .inputValue(),
      /^CCIS/,
    );
    await staffDialog
      .getByLabel("Full name", { exact: true })
      .fill("CCIS staff member");
    await staffDialog
      .getByLabel("Email address", { exact: true })
      .fill("ccis-staff@example.test");
    await staffDialog.getByLabel("Initial password").fill(password);
    await staffDialog
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await staffDialog.waitFor({ state: "hidden" });
    await office
      .getByRole("row")
      .filter({ hasText: "ccis-staff@example.test" })
      .getByText("Active", { exact: true })
      .waitFor();
    await office.screenshot({
      path: path.join(output, "22-office-staff.png"),
    });
    const staffPage = await browser.newPage();
    await staffPage.goto(base);
    await login(staffPage, "ccis-staff@example.test");
    assert.equal(
      await staffPage
        .getByRole("navigation")
        .getByRole("button", { name: "Office staff", exact: true })
        .count(),
      0,
    );
    await staffPage.close();
    await office
      .getByRole("navigation")
      .getByRole("button", { name: "Overview", exact: true })
      .click();
    await office
      .getByRole("button", { name: "File document", exact: true })
      .click();
    const filingOffice = office.getByLabel("Filing office", { exact: true });
    assert.equal(await filingOffice.getAttribute("readonly"), "");
    assert.match(await filingOffice.inputValue(), /^CCIS/);
    const denied = await office.evaluate(async () =>
      (
        await fetch("/api/call", {
          method: "POST",
          headers: { "Content-Type": "application/json", "X-DMS-Request": "1" },
          body: JSON.stringify({
            action: "createDocument",
            payload: { title: "Disallowed HR filing", office_id: "HRM" },
          }),
        })
      ).json(),
    );
    assert.equal(denied.ok, false);
    assert.match(denied.error, /outside your access/);
    await office.screenshot({
      path: path.join(output, "22-office-restricted-filing.png"),
    });

    const chooser = office.waitForEvent("filechooser");
    await office
      .getByRole("button", { name: /^(Choose a document file|Upload the filled-in file)/ })
      .click();
    await (await chooser).setFiles(fixture);
    await office
      .getByRole("button", { name: /LAN faculty memo.txt/ })
      .waitFor();
    await office
      .getByRole("dialog")
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await office.getByRole("dialog").waitFor({ state: "hidden" });
    await office
      .getByRole("button", { name: /LAN faculty memo/ })
      .first()
      .click();
    await office
      .getByRole("button", { name: "Preview document", exact: true })
      .click();
    await office
      .getByText("Faculty memo uploaded from the office web portal.", {
        exact: true,
      })
      .waitFor();
    await office
      .getByRole("button", { name: "Close dialog", exact: true })
      .click();

    assert.equal(
      await other.getByRole("button", { name: /LAN faculty memo/ }).count(),
      0,
    );
    await office
      .getByRole("button", { name: "Send to office", exact: true })
      .click();
    await choose(office, "Receiving office", "HRM");
    await office
      .getByRole("button", { name: "Save changes", exact: true })
      .click();
    await office.getByRole("dialog").waitFor({ state: "hidden" });

    await other
      .getByRole("navigation")
      .getByRole("button", { name: /Received documents/ })
      .click();
    await other
      .getByRole("button", { name: /LAN faculty memo/ })
      .first()
      .click();
    await other
      .getByRole("button", { name: "Preview document", exact: true })
      .click();
    await other
      .getByText("Faculty memo uploaded from the office web portal.", {
        exact: true,
      })
      .waitFor();
    await other
      .getByRole("button", { name: "Close dialog", exact: true })
      .click();
    assert.equal(
      await other
        .getByRole("button", { name: "Edit details", exact: true })
        .count(),
      0,
    );
    await other.screenshot({
      path: path.join(output, "11-office-received.png"),
    });
    const shared = await desktop.evaluate(() => window.dms.call("state"));
    assert.equal(shared.value.user.email, "dco@example.test");
    assert.equal(
      shared.value.documents[0].original_name,
      "LAN faculty memo.txt",
    );
    assert.ok(shared.value.documents[0].destination_opened_at);
    await office
      .getByRole("button", { name: "Close document details", exact: true })
      .click();
    await office
      .getByRole("navigation")
      .getByRole("button", { name: /All documents/ })
      .click();
    await office.screenshot({
      path: path.join(output, "12-office-browser.png"),
    });
    await office.setViewportSize({ width: 390, height: 844 });
    await office.screenshot({
      path: path.join(output, "13-office-mobile.png"),
    });
    assert.equal(
      await office.evaluate(
        () => document.documentElement.scrollWidth > window.innerWidth,
      ),
      false,
    );
    await office.setViewportSize({ width: 1280, height: 850 });
    await office
      .getByRole("navigation")
      .getByRole("button", { name: "Form templates", exact: true })
      .click();
    await office.getByRole("button", { name: /^Preview / }).first().click();
    await office
      .frameLocator('iframe[title="Word document preview"]')
      .getByText("Office request template", { exact: true })
      .waitFor();
    assert.equal(
      await office
        .frameLocator('iframe[title="Word document preview"]')
        .locator("table")
        .count(),
      1,
    );
    await office.setViewportSize({ width: 390, height: 844 });
    await office.screenshot({
      path: path.join(output, "16-template-mobile-preview.png"),
    });
    await office
      .getByRole("button", { name: "Close dialog", exact: true })
      .click();
    await office.setViewportSize({ width: 1280, height: 850 });
    await office
      .getByRole("button", { name: "Use template", exact: true })
      .click();
    const cancelChooser = office.waitForEvent("filechooser");
    await office
      .getByRole("button", { name: /^(Choose a document file|Upload the filled-in file)/ })
      .click();
    await cancelChooser;
    await office
      .locator("input[type=file]")
      .evaluate((el) => el.dispatchEvent(new Event("cancel")));
    await office
      .getByRole("button", { name: /^(Choose a document file|Upload the filled-in file)/ })
      .waitFor();
    await office.route(
      "**/api/upload",
      (route) =>
        route.fulfill({
          status: 503,
          contentType: "application/json",
          body: JSON.stringify({
            ok: false,
            error: "Temporary test connection failure. Try again.",
          }),
        }),
      { times: 1 },
    );
    const failedChooser = office.waitForEvent("filechooser");
    await office
      .getByRole("button", { name: /^(Choose a document file|Upload the filled-in file)/ })
      .click();
    await (await failedChooser).setFiles(fixture);
    await office
      .getByRole("alert")
      .filter({ hasText: "Temporary test connection failure" })
      .waitFor();
    const retryChooser = office.waitForEvent("filechooser");
    await office
      .getByRole("button", { name: /^(Choose a document file|Upload the filled-in file)/ })
      .click();
    await (await retryChooser).setFiles(fixture);
    await office
      .getByRole("button", { name: /LAN faculty memo.txt/ })
      .waitFor();
    await office
      .getByRole("button", { name: "Close dialog", exact: true })
      .click();
    await office
      .getByRole("navigation")
      .getByRole("button", { name: /All documents/ })
      .click();
    const downloadEvent = office.waitForEvent("download");
    await office
      .getByRole("button", { name: "Export register", exact: true })
      .click();
    const download = await downloadEvent;
    assert.equal(download.suggestedFilename(), "BISU-document-register.csv");
    await download.saveAs(path.join(root, "office-register.csv"));
    assert.match(
      fs.readFileSync(path.join(root, "office-register.csv"), "utf8"),
      /LAN faculty memo/,
    );
    const stop = await desktop.evaluate(() =>
      window.dms.serverControl({ action: "stop" }),
    );
    assert.equal(stop.value.running, false);
    const start = await desktop.evaluate(
      (port) => window.dms.serverControl({ action: "start", port }),
      status.value.port,
    );
    assert.equal(start.value.running, true);
    await office.reload();
    await office.getByRole("heading", { name: "Welcome back." }).waitFor();
    assert.equal(errors.length, 0, errors.join("\n"));
    fs.writeFileSync(
      path.join(output, "portal-smoke-result.json"),
      JSON.stringify(
        {
          passed: true,
          errors,
          desktopAndTwoOfficeSessions: true,
          uploadPreviewRouteReceipt: true,
          mobileOverflow: false,
          stopRestartRevokesSessions: true,
        },
        null,
        2,
      ),
    );
    console.log(
      "PASS: desktop main server + two independent office browsers; upload, preview, routing, receipts, download, mobile layout, stop/restart.",
    );
  } catch (e) {
    if (app) {
      const pages = await app.windows();
      if (pages[0])
        await pages[0].screenshot({
          path: path.join(output, "portal-failure-desktop.png"),
        });
    }
    if (browser)
      for (const c of browser.contexts())
        for (const p of c.pages()) {
          console.error((await p.locator("body").innerText()).slice(-2000));
          await p.screenshot({
            path: path.join(
              output,
              `portal-failure-${browser.contexts().indexOf(c)}.png`,
            ),
          });
        }
    throw e;
  } finally {
    if (browser) await browser.close();
    if (app) await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
