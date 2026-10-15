// Pagination with 1,000 documents (disposable workspace): counts, page
// navigation, rows per page, filters resetting to page 1, live refresh
// keeping the page, the activity log, and the compact phone pager.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-paging-"));
const profile = path.join(root, "profile");
const password = "Paging-check-2026";
const TOTAL = 1000;

const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.saveUser({
  name: "CCIS staff",
  email: "staff@example.test",
  password,
  role: "staff",
  office_id: "CCIS",
});
const file = path.join(root, "record.txt");
fs.writeFileSync(file, "Paging fixture record.");
const started = Date.now();
for (let i = 1; i <= TOTAL; i++)
  store.createDocument(
    {
      title: `Record ${String(i).padStart(4, "0")}`,
      office_id: i % 2 ? "CCIS" : "HRM",
    },
    file,
  );
console.log(
  `seeded ${TOTAL} documents in ${((Date.now() - started) / 1000).toFixed(1)}s`,
);
store.close();
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;

const summary = (page) => page.locator(".pager-summary").first().innerText();
const rowCount = (page) => page.locator("table tbody tr").count();

(async () => {
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  let browser;
  try {
    const page = await app.firstWindow();
    page.setDefaultTimeout(30000);
    await page
      .getByLabel("Email address", { exact: true })
      .fill("dco@example.test");
    await page.getByLabel("Password", { exact: true }).fill(password);
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
    // Page sizes are remembered per device; start from the default.
    await page.evaluate(() => localStorage.clear());

    const t0 = Date.now();
    await page
      .getByRole("navigation")
      .getByRole("button", { name: /All documents/ })
      .click();
    await page.locator(".pager-summary").first().waitFor();
    console.log(`All documents opened in ${Date.now() - t0} ms`);
    assert.equal(await summary(page), "Showing 1–25 of 1,000 documents");
    assert.equal(await rowCount(page), 25);

    await page.getByRole("button", { name: "Next page" }).click();
    assert.equal(await summary(page), "Showing 26–50 of 1,000 documents");
    // Live refresh (every 2 s on the desktop) keeps the current page.
    await page.waitForTimeout(4500);
    assert.equal(await summary(page), "Showing 26–50 of 1,000 documents");

    await page.getByRole("button", { name: "Last page" }).click();
    assert.equal(await summary(page), "Showing 976–1,000 of 1,000 documents");
    assert.equal(await rowCount(page), 25);
    await page.screenshot({
      path: path.join(output, "paging-01-last-page.png"),
    });

    // Larger pages keep the reader's place (first visible row stays on screen).
    await page
      .getByRole("group", { name: "Rows per page" })
      .getByRole("button", { name: "100", exact: true })
      .click();
    assert.equal(await summary(page), "Showing 901–1,000 of 1,000 documents");
    assert.equal(await rowCount(page), 100);
    await page.getByRole("button", { name: "Page 1", exact: true }).click();
    assert.equal(await summary(page), "Showing 1–100 of 1,000 documents");
    await page.getByRole("button", { name: "Page 3", exact: true }).click();
    assert.equal(await summary(page), "Showing 201–300 of 1,000 documents");

    // Searching/filtering returns to page 1.
    await page.getByLabel("Filter documents").fill("Record 05");
    assert.equal(await summary(page), "Showing 1–100 of 100 documents");
    assert.equal(
      await page.getByRole("button", { name: "Next page" }).count(),
      0,
    );
    await page.getByLabel("Filter documents").fill("");
    await page
      .getByRole("tab", { name: /In review/ })
      .or(page.locator(".list-tabs button", { hasText: "In review" }))
      .first()
      .click();
    assert.match(await summary(page), /^Showing 1–100 of 1,000 documents$/);

    // Rows per page is remembered on this device.
    await page
      .getByRole("navigation")
      .getByRole("button", { name: "Activity log" })
      .click();
    assert.equal(await summary(page), "Showing 1–25 of 1,000 events");
    await page
      .getByRole("navigation")
      .getByRole("button", { name: /All documents/ })
      .click();
    assert.equal(
      await rowCount(page),
      100,
      "documents page size should be remembered",
    );
    console.log(
      "desktop: counts, navigation, page size, filters, refresh and activity log ok",
    );

    // Phone: compact pager, page fits the screen.
    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await page.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const phone = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    });
    phone.setDefaultTimeout(30000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await phone
      .getByLabel("Email address", { exact: true })
      .fill("staff@example.test");
    await phone.getByLabel("Password", { exact: true }).fill(password);
    await phone.getByRole("button", { name: "Sign in", exact: true }).click();
    await phone.getByRole("heading", { name: "Workspace overview" }).waitFor();
    await phone
      .getByRole("navigation")
      .getByRole("button", { name: /All documents/ })
      .click();
    assert.equal(await summary(phone), "Showing 1–25 of 500 documents"); // CCIS only
    await phone.getByText("1 / 20", { exact: true }).waitFor();
    await phone.getByRole("button", { name: "Next page" }).click();
    await phone.getByText("2 / 20", { exact: true }).waitFor();
    const fits = await phone.evaluate(
      () => window.innerWidth <= document.documentElement.clientWidth + 1,
    );
    assert.ok(fits, "phone page must fit the screen");
    await phone.locator(".pager").scrollIntoViewIfNeeded();
    await phone.screenshot({ path: path.join(output, "paging-02-phone.png") });
    console.log(
      "PASS: 1,000 records paginate correctly on the desktop and on a phone.",
    );
  } finally {
    await browser?.close();
    await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
