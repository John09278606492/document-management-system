// Scanning must keep working on a phone whose portal page was opened
// before the main server was updated/rebuilt (old file names gone), and
// the page must offer a refresh instead of a cryptic error.
// Runs the portal from a disposable copy of dist, then simulates the
// update by replacing that copy with a renamed build.
const { chromium } = require("playwright");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const { Portal } = require("../electron/portal.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-stale-"));
const dist = path.join(root, "dist");
fs.cpSync(path.join(appPath, "dist"), dist, { recursive: true });
const password = "Stale-check-2026";
const store = new Store(path.join(root, "workspace"));
store.setup({ name: "DCO", email: "dco@example.test", password });
store.saveUser({
  name: "Staff",
  email: "staff@example.test",
  password,
  role: "staff",
  office_id: "CCIS",
});
const portal = new Portal(() => store, dist, { host: "127.0.0.1", port: 0 });

(async () => {
  await portal.start();
  const browser = await chromium.launch({ channel: "msedge", headless: true });
  try {
    const page = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    });
    page.setDefaultTimeout(20000);
    await page.goto(`http://127.0.0.1:${portal.port}`);
    await page
      .getByLabel("Email address", { exact: true })
      .fill("staff@example.test");
    await page.getByLabel("Password", { exact: true }).fill(password);
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
    await page
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await page.getByRole("button", { name: "Scan pages with phone" }).click();
    const photo = await page.evaluate(() => {
      const c = document.createElement("canvas");
      c.width = 600;
      c.height = 800;
      const x = c.getContext("2d");
      x.fillStyle = "#3355ff";
      x.fillRect(0, 0, 600, 800);
      return c.toDataURL("image/png").split(",")[1];
    });
    await page.getByLabel("Choose document photos").setInputFiles({
      name: "page.png",
      mimeType: "image/png",
      buffer: Buffer.from(photo, "base64"),
    });
    await page
      .getByRole("button", { name: "Review page 1", exact: true })
      .waitFor();

    // The main server is updated: every old asset name disappears.
    const assets = path.join(dist, "assets");
    for (const f of fs.readdirSync(assets)) {
      const ext = path.extname(f);
      fs.renameSync(
        path.join(assets, f),
        path.join(assets, `${path.basename(f, ext)}-next${ext}`),
      );
    }
    fs.writeFileSync(
      path.join(dist, "version.json"),
      JSON.stringify({ build: "next-build" }),
    );

    await page.getByLabel("PDF file name").fill("Stale page scan");
    await page.getByRole("button", { name: "Use this PDF" }).click();
    const outcome = await Promise.race([
      page
        .getByRole("alert")
        .first()
        .waitFor()
        .then(
          async () =>
            `alert: ${await page.getByRole("alert").first().textContent()}`,
        ),
      page
        .getByText("Stale page scan.pdf")
        .waitFor()
        .then(() => "pdf ready"),
    ]);
    console.log("scan outcome:", outcome);
    assert.equal(
      outcome,
      "pdf ready",
      "scanning must not depend on files that an update removes",
    );
    // The page notices the update and offers a refresh.
    await page.evaluate(() =>
      document.dispatchEvent(new Event("visibilitychange")),
    );
    await page.getByRole("button", { name: "Refresh now" }).waitFor();
    await page.screenshot({
      path: path.join(output, "stale-scan-update-banner.png"),
    });
    // File the scan, then preview it from the stale page: the on-demand
    // viewer file is gone, so a clear refresh message must appear.
    await page.getByRole("button", { name: "Remind me later" }).click();
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    await page
      .getByRole("button", { name: /View Stale page scan/ })
      .first()
      .click();
    await page
      .getByRole("button", { name: "Preview document", exact: true })
      .click();
    await page
      .getByRole("alert")
      .filter({ hasText: "system was updated" })
      .waitFor();
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "Refresh now" })
      .waitFor();
    await page.screenshot({
      path: path.join(output, "stale-viewer-message.png"),
    });
    console.log(
      "PASS: scanning survives a server update; the page offers a refresh.",
    );
  } finally {
    await browser.close();
    await portal.stop();
    store.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
