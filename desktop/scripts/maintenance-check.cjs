// Storage usage, drive warnings, scheduled backups and archive clean-up
// through the real app (disposable workspace). The drive is simulated as
// 91% full with DMS_TEST_DRIVE so warnings can be seen without filling a disk.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const { SCHEDULED_PREFIX } = require("../electron/maintenance.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-maint-ui-"));
const profile = path.join(root, "profile");
const backups = path.join(root, "Scheduled backups");
fs.mkdirSync(backups);
const password = "Maintenance-ui-2026";

const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.saveUser({
  name: "CCIS staff",
  email: "staff@example.test",
  password,
  role: "staff",
  office_id: "CCIS",
});
const file = path.join(root, "memo.txt");
fs.writeFileSync(file, "Archived memo.");
const ids = ["Old memo A", "Old memo B", "Recent memo"].map((title) =>
  store.createDocument({ title, office_id: "CCIS" }, file),
);
ids.forEach((id) => store.setStatus({ id, status: "archived" }));
const yearsAgo = (n) =>
  new Date(Date.now() - n * 365.25 * 86400000).toISOString();
store.run(
  "UPDATE documents SET archived_at=? WHERE id IN (?,?)",
  yearsAgo(6),
  ids[0],
  ids[1],
);
store.run("UPDATE documents SET archived_at=? WHERE id=?", yearsAgo(1), ids[2]);
store.close();

const env = {
  ...process.env,
  DMS_DATA_DIR: profile,
  DMS_PORTAL_PORT: "0",
  DMS_TEST_DRIVE: `${500e9}:${45e9}`, // 91% full
};
delete env.ELECTRON_RUN_AS_NODE;
const scheduledCount = () =>
  fs.readdirSync(backups).filter((n) => n.startsWith(SCHEDULED_PREFIX)).length;
async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}

(async () => {
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  let browser;
  try {
    const page = await app.firstWindow();
    page.setDefaultTimeout(20000);
    await signIn(page, "dco@example.test");

    // System-wide banners for the DCO.
    await page
      .locator(".system-alert")
      .filter({ hasText: "records drive is 91% full" })
      .waitFor();
    const cleanupAlert = page
      .locator(".system-alert")
      .filter({
        hasText: "2 archived documents have been archived for over 5 years",
      });
    await cleanupAlert.waitFor();
    await page.screenshot({ path: path.join(output, "maint-01-alerts.png") });

    // Settings: storage usage.
    await page
      .getByRole("navigation")
      .getByRole("button", { name: /Settings/ })
      .click();
    const storageCard = page.locator(".storage-card");
    await storageCard.getByText("91% full").waitFor();
    await storageCard.getByText(/Document system/).waitFor();
    await storageCard
      .getByText("The drive is getting full", { exact: false })
      .waitFor();

    // Scheduled backups: choose folder, save, back up now.
    await app.evaluate(({ dialog }, folder) => {
      dialog.showOpenDialog = async () => ({
        canceled: false,
        filePaths: [folder],
      });
    }, backups);
    const schedule = page.locator(".schedule-card");
    await schedule.getByRole("button", { name: "Choose folder" }).click();
    await schedule.getByText(backups, { exact: true }).waitFor();
    // Schedule for the next minute so the automatic run can be observed.
    const due = new Date(Date.now() + 75000);
    const hhmm = `${String(due.getHours()).padStart(2, "0")}:${String(due.getMinutes()).padStart(2, "0")}`;
    await schedule.getByLabel("Back up automatically").check();
    await schedule.getByLabel("Time", { exact: true }).fill(hhmm);
    await schedule.getByLabel("Keep the latest").fill("2");
    await schedule.getByRole("button", { name: "Save schedule" }).click();
    await page.getByText("Backup schedule saved.").waitFor();
    await schedule.getByText(/Next backup/).waitFor();
    assert.notEqual(
      await schedule.locator("dd").first().innerText(),
      "Not scheduled",
    );
    await schedule.getByRole("button", { name: "Back up now" }).click();
    await page
      .getByText("Backup saved to the scheduled folder.")
      .waitFor({ timeout: 60000 });
    assert.equal(scheduledCount(), 1);
    await page.screenshot({
      path: path.join(output, "maint-02-settings.png"),
      fullPage: true,
    });

    // The scheduler runs on its own at the chosen minute.
    const started = Date.now();
    while (scheduledCount() < 2 && Date.now() - started < 180000)
      await page.waitForTimeout(3000);
    assert.equal(
      scheduledCount(),
      2,
      "scheduled backup should run automatically",
    );
    console.log(
      `desktop: automatic scheduled backup ran ${Math.round((Date.now() - started) / 1000)}s after waiting`,
    );

    // Archive clean-up: review and confirm.
    await page
      .locator(".cleanup-card")
      .getByRole("button", { name: "Review for permanent deletion" })
      .click();
    const dialog = page.getByRole("dialog");
    await dialog.getByText("Old memo A").waitFor();
    assert.equal(
      await dialog.getByText("Recent memo").count(),
      0,
      "recently archived documents are not offered",
    );
    const del = dialog.getByRole("button", { name: /Permanently delete 2/ });
    assert.ok(await del.isDisabled(), "needs DELETE typed");
    await dialog.getByLabel("Type DELETE to confirm").fill("DELETE");
    await page.screenshot({ path: path.join(output, "maint-03-purge.png") });
    await del.click();
    await page
      .getByText("2 documents permanently deleted", { exact: false })
      .waitFor();
    assert.equal(
      await page
        .locator(".system-alert")
        .filter({ hasText: "archived for over" })
        .count(),
      0,
    );
    console.log("desktop: storage, schedule, automatic backup and clean-up ok");

    // Staff on a phone see the storage warning but not the DCO prompts.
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
    phone.setDefaultTimeout(20000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(phone, "staff@example.test");
    await phone
      .locator(".system-alert")
      .filter({ hasText: "running low on storage" })
      .waitFor();
    assert.equal(
      await phone
        .locator(".system-alert")
        .filter({ hasText: "archived" })
        .count(),
      0,
    );
    await phone.screenshot({
      path: path.join(output, "maint-04-staff-phone.png"),
    });
    console.log(
      "PASS: storage usage and warnings, scheduled backups (manual + automatic), archive clean-up.",
    );
  } finally {
    await browser?.close();
    await app.close();
  }
  const check = new Store(path.join(profile, "workspace"));
  try {
    assert.equal(check.one("SELECT COUNT(*) n FROM documents").n, 1);
    assert.equal(
      check.one(
        "SELECT COUNT(*) n FROM audit WHERE action='Document permanently deleted'",
      ).n,
      2,
    );
  } finally {
    check.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
